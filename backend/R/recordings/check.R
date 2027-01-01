# The owner-run inspection of an original file for M2.4. It downloads one, has it described by
# the decoder and deletes it. It returns no measurement and stores nothing.

# The approved ceiling for everything together, of which the last part is for cleaning up.
FILE_CHECK_SECONDS <- 600
FILE_CHECK_RESERVE_SECONDS <- 15
# An ordinary recording takes about a second.
FILE_CHECK_DECODER_SECONDS <- 120

# Problems that would affect the next download as well.
FILE_CHECK_STOP <- c(
  "authentication_failed", "authorization_denied", "credential_missing", "credential_invalid",
  "rate_limited"
)

# Run the command. `open_client(limit)` loads settings and creates the client, and is not
# called until everything local is in order. Returns the exit status and the text for
# standard output or standard error, so a report is printed whole or not at all.
run_file_check <- function(args, open_client, decode = run_decoder, base = dirname(tempdir()),
                           source_root = "..", seconds = FILE_CHECK_SECONDS,
                           requests = FILE_CHECK_REQUESTS, permitted = LIVE_CHECKS_PERMITTED) {
  failed <- function(text) list(status = 1L, output = NULL, error = text)
  budget <- file_check_budget(seconds - FILE_CHECK_RESERVE_SECONDS, requests)
  tryCatch(
    {
      options <- parse_file_check_arguments(args)
      if (identical(options, "help")) {
        return(list(status = 0L, output = FILE_CHECK_HELP, error = NULL))
      }
      if (options$live && !permitted) config_error(LIVE_CHECKS_REFUSED)
      ids <- if (!is.null(options$list_file)) {
        read_activity_list(options$list_file, source_root, requests[["files"]])
      }
      # Every step below has its own limit. This one covers what lies between them.
      setTimeLimit(elapsed = budget$remaining(), transient = TRUE)
      on.exit(setTimeLimit(elapsed = Inf))

      leftovers <- clean_workspaces(base, source_root)
      with_file <- function(use) {
        workspace <- open_workspace(base, source_root)
        on.exit(workspace$close())
        result <- use(workspace$file)
        result$file_removed <- workspace$close()
        result
      }
      versions <- check_decoder(with_file, decode, budget)

      activities <- list()
      if (options$live) {
        client <- open_client(budget$limit)
        activities <- inspect_activities(client, ids, with_file, decode, budget)
      }
      report <- file_check_report(options$live, ids, versions, leftovers, activities, budget)
      text <- jsonlite::toJSON(report, auto_unbox = TRUE, pretty = TRUE, null = "null", na = "null")
      list(
        status = if (report$needs_attention) 2L else 0L, output = as.character(text), error = NULL
      )
    },
    superset_config_error = function(e) failed(conditionMessage(e)),
    garmin_error = function(e) failed(conditionMessage(e)),
    interrupt = function(e) failed("The check was interrupted. Its temporary file was removed."),
    # Unknown errors are not shown, because they could contain data from a file.
    error = function(e) {
      failed("The check failed unexpectedly. No details are shown, to protect your data.")
    }
  )
}

# Counts and limits every request. Time runs from the start of the command.
file_check_budget <- function(seconds, allowed = FILE_CHECK_REQUESTS) {
  now <- function() proc.time()[["elapsed"]]
  started <- now()
  used <- new.env(parent = emptyenv())
  used$files <- 0L
  used$token_exchanges <- 0L
  remaining <- function() seconds - (now() - started)

  limit <- function(send) {
    # The caller gives its variable the result, which would otherwise call itself.
    force(send)
    function(request) {
      kind <- if (identical(request$operation, "activity_file")) {
        "files"
      } else if (identical(request$path, GARMIN_TOKEN_PATH)) {
        "token_exchanges"
      }
      if (is.null(kind) || used[[kind]] >= allowed[[kind]]) {
        garmin_abort("internal_integration_error", request$operation)
      }
      if (remaining() < 1) garmin_abort("timeout", request$operation)
      used[[kind]] <- used[[kind]] + 1L
      request$timeout <- min(request$timeout, remaining())
      send(request)
    }
  }
  list(
    limit = limit, remaining = remaining, elapsed = function() now() - started,
    requests = function() list(files = used$files, token_exchanges = used$token_exchanges)
  )
}

# Try the whole local path on a harmless file, so that a broken setup costs no download.
check_decoder <- function(with_file, decode, budget) {
  result <- with_file(function(file) {
    writeLines("{}", file)
    decode(file, min(30, budget$remaining()))
  })
  if (identical(result$error, "decoder_unavailable")) {
    config_error("The decoder is not installed. Run: make setup")
  }
  if (!identical(result$report$format, "json") || !result$file_removed) {
    config_error("The decoder does not work on this computer.")
  }
  result$report[c("parser_version", "field_table_version")]
}

inspect_activities <- function(client, ids, with_file, decode, budget) {
  stopped <- NULL
  lapply(seq_along(ids), function(i) {
    label <- paste("Activity", i)
    if (is.null(stopped) && budget$remaining() < 1) stopped <<- "time_limit" # nolint
    if (!is.null(stopped)) {
      return(list(activity = label, outcome = "skipped", reason = stopped))
    }
    result <- with_file(function(file) inspect_activity(client, ids[[i]], file, decode, budget))
    if (result$outcome %in% FILE_CHECK_STOP) stopped <<- "stopped_after_failure" # nolint
    c(list(activity = label), result)
  })
}

inspect_activity <- function(client, id, file, decode, budget) {
  started <- budget$elapsed()
  download <- tryCatch(garmin_download_file(client, id, file_sink(file)), garmin_error = identity)
  seconds <- round(budget$elapsed() - started, 1)
  if (inherits(download, "garmin_error")) {
    return(list(
      outcome = download$category, http_status = download$status,
      # Fixed text of this application, for example which check a file did not pass.
      explanation = conditionMessage(download), download_seconds = seconds
    ))
  }
  decoded <- decode(file, min(FILE_CHECK_DECODER_SECONDS, budget$remaining()))
  report <- decoded$report
  damaged <- vapply(report$recordings, function(r) !is.null(r$error), logical(1))
  outcome <- if (!is.null(decoded$error)) {
    decoded$error
  } else if (!is.null(report$error)) {
    report$error
  } else if (length(damaged) == 0) {
    "no_recording"
  } else if (any(damaged)) {
    "damaged_recording"
  } else {
    "ok"
  }
  kept <- c("format", "packed_bytes", "unpacked_bytes", "entries", "contents", "recordings")
  c(
    list(
      outcome = outcome, http_status = download$status,
      media_type = garmin_media_type(download), download_seconds = seconds,
      decoder_seconds = decoded$seconds, decoder_peak_memory_mib = decoded$peak_memory_mib
    ),
    report[intersect(kept, names(report))]
  )
}

file_check_report <- function(live, ids, versions, leftovers, activities, budget) {
  removed <- vapply(activities, function(a) !isFALSE(a$file_removed), logical(1))
  fine <- vapply(activities, function(a) a$outcome == "ok", logical(1))
  clean <- all(removed) && leftovers$found == leftovers$removed
  list(
    mode = if (live) "live" else "local check, Garmin was not contacted",
    needs_attention = !all(fine) || !clean,
    activities_listed = length(ids),
    parser_version = versions$parser_version,
    field_table_version = versions$field_table_version,
    requests = budget$requests(),
    seconds = round(budget$elapsed(), 1),
    temporary_files = list(
      all_removed = clean, leftovers_found = leftovers$found, leftovers_removed = leftovers$removed
    ),
    activities = activities
  )
}
