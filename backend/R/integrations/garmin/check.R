# The M1.3 live check. It reads a few days of each implemented operation and
# reports field names, types and counts. It returns no value from any record and
# stores nothing.
garmin_capability_check <- function(client, end, days = 7L) {
  # Evaluate now, so that a refusal to create the client is not mistaken for an
  # answer from Garmin.
  force(client)
  end <- garmin_date(end)
  days <- garmin_count("capability_check", days, 28L)
  start <- end - (days - 1L)

  activities <- check_operation("activity_list", function() {
    garmin_list_activities(client, start, end, page_size = 5L, max_pages = 2L)
  })
  # Stop at the first sign that the key or the limits are the problem.
  if (activities$outcome %in% GARMIN_STOP_CHECK) {
    return(list(summarize_check(activities)))
  }
  checks <- list(activities)
  if (length(activities$records) > 0) {
    id <- activities$records[[1]]$source_record_id
    checks <- c(checks, list(check_operation("activity_detail", function() {
      garmin_result("activity_detail", list(garmin_get_activity(client, id)))
    })))
  }
  for (operation in c("sleep_daily", "hrv_daily", "daily_summary", "weight")) {
    if (checks[[length(checks)]]$outcome %in% GARMIN_STOP_CHECK) break
    checks <- c(checks, list(check_operation(operation, function() {
      garmin_daily(client, operation, start, end)
    })))
  }
  lapply(checks, summarize_check)
}

GARMIN_STOP_CHECK <- c(
  "authentication_failed", "credential_missing", "credential_invalid", "rate_limited"
)

check_operation <- function(operation, read) {
  result <- tryCatch(read(), garmin_error = identity)
  if (inherits(result, "garmin_error")) {
    return(list(
      operation = operation, outcome = result$category, http_status = result$status,
      complete = FALSE, records = list()
    ))
  }
  list(
    operation = operation,
    outcome = if (is.null(result$error)) "ok" else result$error$category,
    http_status = if (is.null(result$error)) 200L else result$error$status,
    complete = result$complete, records = result$records
  )
}

summarize_check <- function(check) {
  payloads <- lapply(check$records, function(r) r$payload)
  flat <- lapply(payloads, describe_fields)
  fields <- sort(unique(unlist(lapply(flat, names))))
  list(
    operation = check$operation, outcome = check$outcome, http_status = check$http_status,
    complete = check$complete, records = length(payloads),
    issues = as.list(table(unlist(lapply(check$records, function(r) r$issues)))),
    withheld = sort(unique(unlist(lapply(
      check$records, function(r) r$provenance$withheld_fields
    )))),
    fields = lapply(stats::setNames(fields, fields), function(field) {
      types <- unlist(lapply(flat, function(f) if (field %in% names(f)) f[[field]]))
      as.list(table(types))
    })
  )
}

# Map each field to a type name. Lists are described by their first element. A
# name that does not look like a field name could be data, so it is masked.
describe_fields <- function(value, prefix = "", depth = 0L) {
  if (!is.list(value) || length(value) == 0 || depth == 4L) {
    type <- if (is.null(value)) "null" else if (is.list(value)) "list" else class(value)[1]
    return(stats::setNames(list(type), if (nzchar(prefix)) prefix else "."))
  }
  if (is.null(names(value))) {
    return(describe_fields(value[[1]], paste0(prefix, "[]"), depth + 1L))
  }
  keys <- ifelse(grepl("^[A-Za-z_][A-Za-z0-9_]{0,60}$", names(value)), names(value), "(masked)")
  described <- Map(function(item, key) {
    describe_fields(item, if (nzchar(prefix)) paste0(prefix, ".", key) else key, depth + 1L)
  }, unname(value), keys)
  do.call(c, unname(described))
}
