# The live check for M1.3. It reads a few days of each implemented operation and
# reports outcomes, documented field names, types and counts. It returns no value
# from any record and stores nothing.

# Run the command. `open_client` loads settings and creates the client, and is not
# called until the arguments are accepted. Returns the exit status and the text for
# standard output or standard error, so a report is printed whole or not at all.
# The requests here are outside of the stages and of their accounting. So since M2.6 this version
# refuses them. Garmin is contacted through garmin_sync.R only.
LIVE_CHECKS_PERMITTED <- FALSE
LIVE_CHECKS_REFUSED <- paste(
  "This check is switched off, because it is outside of the approved stages.",
  "Nothing was requested."
)

run_garmin_check <- function(args, open_client, today = Sys.Date(),
                             permitted = LIVE_CHECKS_PERMITTED) {
  failed <- function(text) list(status = 1L, output = NULL, error = text)
  tryCatch(
    {
      dates <- parse_check_arguments(args, today)
      if (identical(dates, "help")) {
        return(list(status = 0L, output = GARMIN_CHECK_HELP, error = NULL))
      }
      if (!permitted) config_error(LIVE_CHECKS_REFUSED)
      report <- garmin_capability_check(open_client(), dates$from, dates$to)
      text <- jsonlite::toJSON(report, auto_unbox = TRUE, pretty = TRUE, na = "null")
      problem <- vapply(report, function(r) {
        r$outcome != "skipped" && !(r$outcome == "ok" && r$complete)
      }, logical(1))
      list(status = if (any(problem)) 2L else 0L, output = as.character(text), error = NULL)
    },
    superset_config_error = function(e) failed(conditionMessage(e)),
    garmin_error = function(e) failed(conditionMessage(e)),
    # Unknown errors are not shown, because they could contain response data.
    error = function(e) {
      failed("The check failed unexpectedly. No details are shown, to protect your data.")
    }
  )
}

# Always reports all six operations, in a fixed order. At most seven reads: two
# pages of activities, one activity, and one request for each kind of health data.
garmin_capability_check <- function(client, from, to) {
  # Evaluate now, so that a refusal to create the client is not mistaken for an
  # answer from Garmin.
  force(client)
  state <- new.env(parent = emptyenv())
  state$stopped <- FALSE
  check <- function(operation, read) {
    if (state$stopped) {
      return(skipped_check(operation, "stopped_after_failure"))
    }
    result <- check_operation(client, operation, read)
    state$stopped <- result$outcome %in% GARMIN_STOP_CHECK
    result
  }

  activities <- check("activity_list", function() {
    garmin_list_activities(client, from, to, page_size = 5L, max_pages = 2L)
  })
  id <- first_activity_id(activities$records)
  detail <- if (state$stopped || !is.na(id)) {
    check("activity_detail", function() {
      garmin_result("activity_detail", list(garmin_get_activity(client, id)))
    })
  } else {
    skipped_check("activity_detail", if (length(activities$records) > 0) {
      "no_valid_activity_identifier"
    } else if (activities$outcome == "ok") {
      "no_activity_records"
    } else {
      "activity_list_failed"
    })
  }
  daily <- lapply(c("sleep_daily", "hrv_daily", "daily_summary", "weight"), function(operation) {
    check(operation, function() garmin_daily(client, operation, from, to))
  })
  lapply(c(list(activities, detail), daily), summarize_check)
}

# Problems with the credential or the rate limit affect every later request. Any
# other failure, including a refused permission, can be specific to one operation.
GARMIN_STOP_CHECK <- c(
  "authentication_failed", "credential_missing", "credential_invalid", "rate_limited"
)

# The first activity inside the range with a usable identifier. Activities arrive
# oldest first, so the choice is the same every time.
first_activity_id <- function(records) {
  for (record in records) {
    outside <- "outside_requested_range" %in% record$issues
    if (!outside && is_activity_id(record$source_record_id)) {
      return(record$source_record_id)
    }
  }
  NA_character_
}

# An operation that was never attempted. It has no HTTP status.
skipped_check <- function(operation, reason) {
  list(
    operation = operation, outcome = "skipped", reason = reason, http_status = NA_integer_,
    complete = FALSE, records = list()
  )
}

check_operation <- function(client, operation, read) {
  result <- tryCatch(read(), garmin_error = identity)
  if (inherits(result, "garmin_error")) {
    return(list(
      operation = operation, outcome = result$category, reason = NA_character_,
      http_status = result$status, complete = FALSE, records = list()
    ))
  }
  list(
    operation = operation,
    outcome = if (is.null(result$error)) "ok" else result$error$category,
    reason = if (result$complete) NA_character_ else result$stop_reason,
    http_status = if (is.null(result$error)) client$last_status() else result$error$status,
    complete = result$complete, records = result$records
  )
}

summarize_check <- function(check) {
  records <- check$records
  flat <- lapply(records, function(r) describe_fields(r$payload))
  names <- sort(unique(unlist(lapply(flat, names))))
  invalid <- sum(vapply(records, function(r) r$validation_status != "valid", logical(1)))
  withheld <- unlist(lapply(records, function(r) r$provenance$withheld_fields))
  list(
    operation = check$operation, outcome = check$outcome, reason = check$reason,
    http_status = check$http_status, complete = check$complete,
    records = length(records), valid_records = length(records) - invalid,
    invalid_records = invalid,
    # Issues are built from this application's own field list, never from a response.
    issues = as.list(table(unlist(lapply(records, function(r) r$issues)))),
    withheld = as.list(sort(unique(reportable_name(withheld)))),
    missing = count_missing(names(GARMIN_OPERATIONS[[check$operation]]$fields), flat),
    fields = lapply(stats::setNames(names, names), function(field) {
      as.list(table(unlist(lapply(flat, function(f) unlist(f[names(f) == field])))))
    })
  )
}

# How many records lack each checked field. A null is not missing: it is counted
# as a type in `fields`.
count_missing <- function(expected, flat) {
  counts <- lapply(stats::setNames(expected, expected), function(field) {
    present <- vapply(flat, function(f) {
      any(names(f) == field | startsWith(names(f), paste0(field, ".")))
    }, logical(1))
    sum(!present)
  })
  counts[counts > 0]
}

# A name Garmin documents is safe to print. Any other could be data.
reportable_name <- function(name) {
  name[!name %in% GARMIN_DOCUMENTED_FIELDS] <- "(undocumented)"
  name
}

# Map each field to a type name. Lists are described by their first element.
describe_fields <- function(value, prefix = "", depth = 0L) {
  if (!is.list(value) || length(value) == 0 || depth == 4L) {
    type <- if (is.null(value)) "null" else if (is.list(value)) "list" else class(value)[1]
    return(stats::setNames(list(type), if (nzchar(prefix)) prefix else "."))
  }
  if (is.null(names(value))) {
    return(describe_fields(value[[1]], paste0(prefix, "[]"), depth + 1L))
  }
  described <- Map(function(item, key) {
    describe_fields(item, if (nzchar(prefix)) paste0(prefix, ".", key) else key, depth + 1L)
  }, unname(value), reportable_name(names(value)))
  do.call(c, unname(described))
}
