# From the stored revisions of one entity to its canonical values. Pure functions:
# the same revisions and rules always give the same interpretation.

# Behavior that is written in R. Changes together with it.
NORMALIZATION <- "superset-normalization/1"

# The table of each domain, and what cannot be missing.
CANONICAL_TABLES <- list(
  activity = list(table = "core_activities", required = "activity.start_local"),
  daily_health = list(table = "core_daily_health"),
  sleep = list(table = "core_sleep_sessions"),
  body_measurement = list(
    table = "core_body_measurements", required = c("body.measured_at", "body.local_date")
  )
)
RUNNING_TABLE <- "core_running_activities"

# `sources` is a named list, one element for each operation that has a usable
# revision: its payload, the issues of its validation, and its revision id.
# Returns tables (a list of column values each) and statuses, or a problem code.
interpret <- function(domain, identity_key, sources, dictionary) {
  found <- lapply(usable_metrics(dictionary, domain), reconcile, sources = sources)
  names(found) <- vapply(found, `[[`, "", "metric")
  for (metric in CANONICAL_TABLES[[domain]]$required) {
    # Where the two forms disagree, the owner's rule applies here too: no value.
    if (is.null(found[[metric]]$value) && !identical(found[[metric]]$status, "unresolved")) {
      return(list(problem = found[[metric]]$reason))
    }
  }
  found <- switch(domain, activity = end_after_start(found), sleep = rem_if_capable(found), found)
  tables <- list()
  for (item in found) {
    column <- strsplit(item$column, ".", fixed = TRUE)[[1]]
    tables[[column[1]]][column[2]] <- list(item$value)
  }
  main <- CANONICAL_TABLES[[domain]]$table
  key <- sub("^[a-z]+:", "", identity_key)
  tables[[main]] <- c(tables[[main]], switch(domain,
    activity = activity_context(tables[[main]], key, dictionary$activity_types),
    daily_health = daily_context(key, sources),
    sleep = list(sleep_date = key),
    body_measurement = list(time_precision = "second")
  ))
  if (domain == "activity" && tables[[main]]$activity_type != "running") {
    tables[[RUNNING_TABLE]] <- NULL
    found <- Filter(function(item) !startsWith(item$column, RUNNING_TABLE), found)
  }
  list(tables = tables, statuses = Filter(function(item) !is.null(item$status), unname(found)))
}

# ---- One measurement --------------------------------------------------------------

# Compare every place that states this measurement (owner decision OD-06).
# - One valid value, or several equal ones: use it.
# - Different valid values: NULL and unresolved. No form is preferred, and nothing is
#   averaged.
# - No valid value: NULL, with the reason if there is one.
# Both forms go through the same conversion, so equal values are exactly equal and no
# tolerance is needed.
reconcile <- function(metric, sources) {
  readings <- Filter(Negate(is.null), lapply(metric$sources, function(source) {
    record <- sources[[source$operation]]
    if (!is.null(record)) {
      c(read_value(record, source, metric$validation), revision_id = record$revision_id)
    }
  }))
  result <- list(metric = metric$metric, column = metric$column)
  state <- vapply(readings, `[[`, "", "state")
  values <- unique(lapply(readings[state == "valid"], `[[`, "value"))
  if (length(values) == 1) {
    result$value <- values[[1]]
    return(result)
  }
  explain <- function(status, reason, revision_id = NA) {
    c(result, status = status, reason = reason, revision_id = revision_id)
  }
  if (length(values) > 1) {
    return(explain("unresolved", "source_disagreement"))
  }
  for (kind in c("invalid", "source_null")) {
    if (any(state == kind)) {
      first <- readings[state == kind][[1]]
      return(explain(kind, first$reason, first$revision_id))
    }
  }
  if (isTRUE(metric$expected)) explain("absent", "not_in_source") else result
}

# One place: valid with a value, invalid, source_null or absent.
read_value <- function(record, source, rules) {
  issues <- record$issues[!record$issues$code %in% NOTICES, ]
  # A problem with a parent concerns everything below it.
  hit <- issues$path == source$path | startsWith(source$path, paste0(issues$path, "."))
  if (any(hit)) {
    return(list(state = "invalid", reason = issues$code[hit][1]))
  }
  value <- record$payload
  for (name in strsplit(source$path, ".", fixed = TRUE)[[1]]) {
    if (is.null(value)) {
      return(list(state = "source_null", reason = "null_in_source"))
    }
    if (!name %in% names(value)) {
      return(list(state = "absent"))
    }
    value <- value[[name]]
  }
  if (is.null(value)) {
    return(list(state = "source_null", reason = "null_in_source"))
  }
  value <- CONVERSIONS[[source$conversion]]$fn(value)
  if (is.null(value)) {
    return(list(state = "invalid", reason = "type"))
  }
  for (rule in unlist(rules)) {
    if (!isTRUE(VALIDATION_RULES[[rule]](value))) {
      return(list(state = "invalid", reason = rule))
    }
  }
  list(state = "valid", value = value)
}

# ---- Context that is not a measurement --------------------------------------------

end_after_start <- function(found) {
  start <- found[["activity.start_utc"]]$value
  end <- found[["activity.end_utc"]]$value
  if (!is.null(start) && !is.null(end) && end < start) {
    found[["activity.end_utc"]] <- list(
      metric = "activity.end_utc", column = found[["activity.end_utc"]]$column,
      status = "invalid", reason = "before_start", revision_id = NA
    )
  }
  found
}

# A device that cannot detect REM sleep reports none. That zero is not a measurement.
rem_if_capable <- function(found) {
  rem <- found[["sleep.rem"]]
  if (identical(found[["sleep.rem_capable"]]$value, 0L) && identical(rem$value, 0)) {
    found[["sleep.rem"]] <- list(
      metric = rem$metric, column = rem$column, status = "not_applicable",
      reason = "device_not_rem_capable", revision_id = NA
    )
  }
  found
}

activity_context <- function(values, external_id, types) {
  type <- values$source_type_key
  known <- !is.null(type) && type %in% names(types)
  c(
    list(
      external_id = external_id,
      activity_type = if (known) types[[type]] else "unknown",
      local_date = if (!is.null(values$start_local)) substr(values$start_local, 1, 10)
    ),
    zone_context(values$start_utc, values$start_local, values$time_zone)
  )
}

# How far the time zone can be trusted. The zone is checked against the source's own
# two times. The zone of this computer or of the owner today is never used.
zone_context <- function(utc, local, zone) {
  offset <- utc_offset(utc, local)
  if (is.null(local) || (!is.null(utc) && is.null(offset))) {
    return(list(zone_basis = "conflict"))
  }
  basis <- if (is.null(zone)) {
    if (is.null(offset)) "none" else "offset_only"
  } else {
    seconds <- as.numeric(as_seconds(local))
    # Without a UTC time, the zone is only refused if its clocks never showed this
    # time. In the hour that occurs twice, nobody can tell which one it was.
    instants <- if (is.null(utc)) seconds + seq(-24, 24, 0.25) * 3600 else as_seconds(utc)
    instants <- as.POSIXct(instants, origin = "1970-01-01", tz = "UTC")
    shown <- format(instants, LOCAL_FORMAT, tz = zone)
    if (local %in% shown) "source_zone" else "conflict"
  }
  list(utc_offset_s = offset, zone_basis = basis)
}

LOCAL_FORMAT <- "%Y-%m-%dT%H:%M:%S"
as_seconds <- function(time) as.numeric(as.POSIXct(time, format = LOCAL_FORMAT, tz = "UTC"))

# Local minus UTC in seconds, or NULL if unknown or longer than a day.
utc_offset <- function(utc, local) {
  if (is.null(utc) || is.null(local)) {
    return(NULL)
  }
  offset <- as_seconds(local) - as_seconds(utc)
  if (abs(offset) <= 86400) offset
}

# A day can start and end with different offsets, for example when clocks change.
daily_context <- function(local_date, sources) {
  at <- function(end, zone, conversion) {
    path <- paste0("wellnessChronology.", end, "Timestamp", zone)
    source <- list(path = path, conversion = conversion)
    read_value(sources$daily_summary, source, NULL)$value
  }
  offset <- function(end) utc_offset(at(end, "Gmt", "utc_time"), at(end, "Local", "local_time"))
  list(
    local_date = local_date, utc_offset_start_s = offset("start"), utc_offset_end_s = offset("end")
  )
}
