# From one item of a provider's answer to a record that may be stored: privacy
# filter, serialization, hash, identity and validation. Pure functions. Nothing
# here touches the database.

VALIDATION <- "garmin-validation/1"

# What each operation is a record of, what identifies it, and what is checked.
# Measurements are never negative, except elevations. Unusual values are allowed.
RAW_OPERATIONS <- list(
  activity_list = list(
    domain = "activity", basis = "id", identity = "activityId",
    required = "startTimeLocal", local = "startTimeLocal", utc = c("startTimeGMT", "endTimeGMT")
  ),
  activity_detail = list(
    domain = "activity", basis = "id", identity = "activityId",
    required = "summaryDTO.startTimeLocal", local = "summaryDTO.startTimeLocal",
    utc = c("summaryDTO.startTimeGMT", "metadataDTO.lastUpdateDate", "metadataDTO.uploadedDate"),
    updated = "metadataDTO.lastUpdateDate"
  ),
  daily_summary = list(
    domain = "daily_health", basis = "date", identity = "calendarDate", required = "calendarDate",
    local = paste0("wellnessChronology.", c("start", "end"), "TimestampLocal"),
    utc = paste0("wellnessChronology.", c("start", "end"), "TimestampGmt")
  ),
  sleep_daily = list(
    domain = "sleep", basis = "date", identity = "calendarDate", required = "calendarDate"
  ),
  hrv_daily = list(
    domain = "hrv_daily", basis = "date", identity = "calendarDate", required = "calendarDate"
  ),
  weight = list(
    domain = "body_measurement", basis = "time", identity = "timestampGMT",
    required = "calendarDate"
  )
)
SIGNED_FIELDS <- "(avg|min|max)Elevation$"

# Found while filtering or reading a page. They cannot be found again from the
# stored payload, so a later validation takes them over from the first one.
FILTER_ISSUES <- c(
  "type", "number_as_text", "not_finite", "too_long", "not_object", "repeated_names",
  "too_deep", "too_large", "identity_conflict"
)
# The whole record is unusable.
RECORD_ISSUES <- c(
  "not_object", "repeated_names", "too_deep", "too_large", "identity_missing", "identity_conflict"
)
# Worth knowing, but nothing in the record is unusable.
NOTICES <- "provider_time_regressed"

prepare_record <- function(item, operation, rules) {
  allowed <- rules$policy[[operation]]
  problem <- structure_problem(item)
  filtered <- if (is.null(problem)) filter_record(item, allowed)
  payload <- if (is.null(problem)) canonical_json(filtered$payload)
  if (is.null(problem) && nchar(payload, "bytes") > JSON_LIMITS$payload_bytes) {
    problem <- "too_large"
  }
  if (!is.null(problem)) {
    # Keep nothing but the identity, and that only if it is stated once.
    identity <- if (is_json_object(item)) item[names(item) == RAW_OPERATIONS[[operation]]$identity]
    if (length(identity) != 1) identity <- stats::setNames(list(), character())
    filtered <- filter_record(identity, allowed)
    filtered$issues <- rbind(filtered$issues, issue("", problem))
    payload <- canonical_json(filtered$payload)
  }
  record <- list(
    payload = payload, sha256 = sha256_text(payload), issues = filtered$issues,
    unlisted = filtered$unlisted, identity_key = record_identity(filtered$payload, operation),
    updated_at = provider_update_time(filtered$payload, operation)
  )
  record$known_key <- record$identity_key
  if (is.na(record$identity_key)) record$identity_key <- unresolved_key(record)
  record
}

# Two different records with one key in the same answer cannot both be right, so
# neither gets the key. An exact repeat is dropped and counted.
resolve_page <- function(records, operation) {
  if (length(records) == 0) {
    return(list(records = records, repeats = 0L))
  }
  content <- vapply(records, function(r) paste(r$sha256, issue_text(r$issues)), "")
  keys <- vapply(records, `[[`, "", "identity_key")
  repeated <- duplicated(paste(keys, content))
  records <- records[!repeated]
  keys <- keys[!repeated]
  records <- lapply(records, function(record) {
    if (sum(keys == record$identity_key) > 1) {
      record$issues <- rbind(
        record$issues, issue(RAW_OPERATIONS[[operation]]$identity, "identity_conflict")
      )
      record$identity_key <- unresolved_key(record)
    }
    record
  })
  list(records = records, repeats = sum(repeated))
}

# This only stops the same bad record from being saved again and again. The problems
# count, because little may be left of the payload.
unresolved_key <- function(record) {
  paste0("unresolved:", sha256_text(paste(record$payload, issue_text(record$issues))))
}

record_identity <- function(payload, operation) {
  spec <- RAW_OPERATIONS[[operation]]
  value <- pick(payload, spec$identity)
  usable <- !is.null(value) && switch(spec$basis,
    id = is_activity_id(garmin_id(value)),
    date = is_calendar_date(value),
    time = is.numeric(value) && is_activity_id(garmin_id(value))
  )
  if (!usable) {
    return(NA_character_)
  }
  paste0(spec$basis, ":", if (spec$basis == "date") value else garmin_id(value))
}

provider_update_time <- function(payload, operation) {
  time <- strict_time(without_z(pick(payload, RAW_OPERATIONS[[operation]]$updated)))
  if (is.na(time)) NA_character_ else paste0(time, "Z")
}

is_calendar_date <- function(value) {
  is.character(value) && !is.na(garmin_date(value))
}

# garmin_time() also accepts a date alone, 24:00:00 and leap seconds. None of them
# is a stored time. Returns YYYY-MM-DDTHH:MM:SS, cut to the second.
strict_time <- function(value) {
  time <- garmin_time(value)
  if (grepl("T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]$", time)) time else NA_character_
}

# Garmin's examples leave out the "Z" of a UTC time. With it, nothing is unclear.
without_z <- function(value) if (is.character(value)) sub("Z$", "", value) else value

# Problems of one record under these rules. `carried` are the filter's problems,
# and `previous_update` is the provider's update time of the revision before.
validate_record <- function(payload, operation, carried, updated_at = NA, previous_update = NA) {
  spec <- RAW_OPERATIONS[[operation]]
  report <- new.env(parent = emptyenv())
  report$issues <- carried
  add <- function(path, code) report$issues <- rbind(report$issues, issue(path, code))
  if (is.na(record_identity(payload, operation))) {
    add(spec$identity, "identity_missing")
  }
  for (path in spec$required) {
    if (is.null(pick(payload, path))) add(path, "missing")
  }
  fields <- unlist_payload(payload)
  for (path in names(fields)) {
    value <- fields[[path]]
    if (path == "calendarDate" && !is_calendar_date(value)) add(path, "date")
    if (path %in% spec$local && is.na(strict_time(value))) add(path, "time")
    if (path %in% spec$utc && is.na(strict_time(without_z(value)))) add(path, "time")
    if (is.numeric(value) && value < 0 && !grepl(SIGNED_FIELDS, path)) add(path, "negative")
  }
  if (!is.na(updated_at) && !is.na(previous_update) && updated_at < previous_update) {
    add(spec$updated, "provider_time_regressed")
  }
  issues <- unique(report$issues)
  serious <- issues$code %in% RECORD_ISSUES | issues$path %in% spec$required
  outcome <- if (any(serious)) {
    "quarantined"
  } else if (any(!issues$code %in% NOTICES)) {
    "partial"
  } else {
    "valid"
  }
  list(outcome = outcome, issues = issues)
}

# A flat list of the values that are present and not null, named by path.
unlist_payload <- function(payload, prefix = "") {
  flat <- list()
  for (name in names(payload)) {
    value <- payload[[name]]
    path <- paste0(prefix, name)
    if (is.list(value)) {
      flat <- c(flat, unlist_payload(value, paste0(path, ".")))
    } else if (!is.null(value)) {
      flat[[path]] <- value
    }
  }
  flat
}

issue_text <- function(issues) {
  issues <- issues[issues$code %in% FILTER_ISSUES, ]
  paste(sort(paste(issues$path, issues$code), method = "radix"), collapse = ";")
}
