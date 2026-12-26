# Source records: one item from Garmin plus where it came from. This is the
# contract between the adapter and future ingestion, not a database schema.

GARMIN_SCHEMA <- "garmin-personal-api/1.0.0"

# Removed from every record at any depth before anything else sees it. Positions
# are not needed until the owner decides on GPS retention, and names, profiles and
# other people's comments are never needed. The names of removed fields are kept.
GARMIN_WITHHELD <- paste0(
  "(latitude|longitude)$|polyline|^locationName$|^owner[A-Z]|^activityLike|",
  "^userProfile(Id|Pk)$|^userId$|",
  "^(displayName|fullName|comments|userInfoDto|activityImages|videoUrl)$"
)

# An invalid record is kept and marked. Dropping it would hide a loss, and
# failing would let one bad day block all the others.
garmin_record <- function(payload, operation, client, range = NULL) {
  spec <- GARMIN_OPERATIONS[[operation]]
  if (!is.list(payload) || is.null(names(payload))) {
    garmin_abort("invalid_response", operation, detail = "A record is not an object.")
  }
  withheld <- new.env()
  withheld$names <- character()
  payload <- withhold_fields(payload, withheld)

  issues <- garmin_issues(payload, spec)
  local <- garmin_time(pick(payload, spec$local))
  source_date <- if (is.na(local)) NA_character_ else substr(local, 1, 10)
  in_range <- is.null(range) || is.na(source_date) ||
    (source_date >= range$start && source_date <= range$end)
  if (!in_range) {
    issues <- c(issues, "outside_requested_range")
  }

  list(
    source = "garmin",
    operation = operation,
    source_record_id = if (is.null(spec$id)) NA_character_ else garmin_id(pick(payload, spec$id)),
    retrieved_at_utc = format(client$clock(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    source_timestamp_utc = garmin_observed_at(payload, spec),
    source_date = source_date,
    source_updated_at_utc = as_utc(garmin_time(pick(payload, "metadataDTO.lastUpdateDate"))),
    schema_reference = paste0(GARMIN_SCHEMA, "#", spec$schema),
    payload = payload,
    validation_status = if (length(issues) == 0) "valid" else "invalid",
    issues = issues,
    provenance = list(
      route = spec$path, requested_range = range, withheld_fields = sort(unique(withheld$names))
    )
  )
}

withhold_fields <- function(value, withheld) {
  if (!is.list(value)) {
    return(value)
  }
  if (!is.null(names(value))) {
    hidden <- grepl(GARMIN_WITHHELD, names(value), ignore.case = TRUE)
    withheld$names <- c(withheld$names, names(value)[hidden])
    value <- value[!hidden]
  }
  lapply(value, withhold_fields, withheld = withheld)
}

# Read a nested field by a dotted name. NULL means missing or null.
pick <- function(payload, name) {
  if (is.null(name)) {
    return(NULL)
  }
  for (part in strsplit(name, ".", fixed = TRUE)[[1]]) {
    if (!is.list(payload)) {
      return(NULL)
    }
    payload <- payload[[part]]
  }
  payload
}

garmin_issues <- function(payload, spec) {
  issues <- character()
  for (field in names(spec$fields)) {
    value <- pick(payload, field)
    if (is.null(value)) {
      if (field %in% spec$required) issues <- c(issues, paste0("missing:", field))
    } else if (!garmin_type_ok(value, spec$fields[[field]])) {
      issues <- c(issues, paste0("type:", field))
    }
  }
  issues
}

garmin_type_ok <- function(value, type) {
  if (type == "object") {
    return(is.list(value) && (length(value) == 0 || !is.null(names(value))))
  }
  if (length(value) != 1 || is.list(value)) {
    return(FALSE)
  }
  switch(type,
    id = !is.na(garmin_id(value)),
    text = is.character(value),
    # Every checked quantity is a duration, distance, rate or amount. None can be
    # negative, and a number sent as text is not converted.
    measure = is.numeric(value) && is.finite(value) && value >= 0,
    date = !is.na(garmin_date(value)),
    time = !is.na(garmin_time(value))
  )
}

# Identifiers are 64-bit integers, so they are carried as text. A double is exact
# only up to 2^53. Above that the JSON parser already returns text.
garmin_id <- function(value) {
  number <- is.numeric(value) && length(value) == 1 && is.finite(value)
  if (number && value == floor(value) && value >= 0 && value <= 2^53 - 1) {
    value <- format(value, scientific = FALSE, digits = 22, trim = TRUE)
  }
  if (is.character(value) && length(value) == 1 && grepl("^[0-9]{1,19}$", value)) {
    value
  } else {
    NA_character_
  }
}

# Garmin writes times without a zone, with a space or a "T", and the field name
# says whether they are local or UTC. Returns "YYYY-MM-DDTHH:MM:SS", or only the
# date when that is all there is. Fractions of a second remain in the payload.
garmin_time <- function(value) {
  if (!is.character(value) || length(value) != 1) {
    return(NA_character_)
  }
  if (!is.na(garmin_date(value))) {
    return(value)
  }
  pattern <- "^([0-9]{4}-[0-9]{2}-[0-9]{2})[T ]([0-9]{2}:[0-9]{2}:[0-9]{2})([.][0-9]+)?$"
  if (!grepl(pattern, value)) {
    return(NA_character_)
  }
  text <- sub(pattern, "\\1T\\2", value)
  if (is.na(as.POSIXct(text, format = "%Y-%m-%dT%H:%M:%S", tz = "UTC"))) NA_character_ else text
}

as_utc <- function(time) {
  if (is.na(time) || nchar(time) != 19) NA_character_ else paste0(time, "Z")
}

# When the observation happened, only where Garmin documents that clearly.
garmin_observed_at <- function(payload, spec) {
  if (!is.null(spec$epoch)) {
    milliseconds <- pick(payload, spec$epoch)
    if (!is.null(milliseconds) && garmin_type_ok(milliseconds, "measure")) {
      time <- as.POSIXct(milliseconds / 1000, origin = "1970-01-01", tz = "UTC")
      return(format(time, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"))
    }
  }
  as_utc(garmin_time(pick(payload, spec$utc)))
}
