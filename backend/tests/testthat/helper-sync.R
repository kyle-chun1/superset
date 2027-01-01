# A synthetic provider for whole synchronizations. It stands in for the network only: the
# client, the request gate, storage and interpretation are the real ones. Everything in it is
# invented, and time passes only when something waits or a request is made.

SYNC_NOW <- as.numeric(as.POSIXct("2030-06-15 12:00:00", tz = "UTC"))
DAY <- 86400

# One clock for everything, also for the times that storage writes.
local_sync_clock <- function(env = parent.frame(), now = SYNC_NOW) {
  time <- new.env()
  time$wall <- now
  time$up <- 1000
  time$boot <- "first start"
  time$waits <- numeric()
  time$pass <- function(seconds) {
    time$wall <- time$wall + seconds
    time$up <- time$up + seconds
  }
  time$clock <- list(
    now = function() time$wall, uptime = function() time$up, boot = function() time$boot,
    random = function() 0.5,
    sleep = function(seconds) {
      time$waits <- c(time$waits, seconds)
      time$pass(seconds)
    }
  )
  original <- utc_now
  assign("utc_now", function() utc_text(time$wall), envir = globalenv())
  do.call(on.exit, list(bquote(assign("utc_now", .(original), envir = globalenv())), add = TRUE),
          envir = env)
  time
}

# `start` is UTC as "YYYY-MM-DD HH:MM:SS". The local time is five hours behind.
invented_activity <- function(id, start, elapsed = 4, type = "running", ...) {
  utils::modifyList(list(
    id = as.character(id), start = as.numeric(as.POSIXct(start, tz = "UTC")), elapsed = elapsed,
    type = type, name = "SYNTHETIC RUN", distance = 5000, file = TRUE, file_start = NULL,
    file_elapsed = NULL, sport = NULL, manual = FALSE, heart_rate = 120
  ), list(...), keep.null = TRUE)
}

garmin_clock <- function(seconds, zone = 0) {
  format(as.POSIXct(seconds + zone, origin = "1970-01-01", tz = "UTC"), "%Y-%m-%d %H:%M:%S",
         tz = "UTC")
}

fake_provider <- function(time) {
  p <- new.env()
  p$activities <- list()
  p$days <- list(daily_summary = character(), sleep_daily = character(), hrv_daily = character(),
                 weight = character())
  p$value <- 60
  p$log <- data.frame()
  p$tokens <- 0L
  p$answer <- function(request, number) NULL # replaces an answer, for failures
  p$latency <- 0.2

  p$add <- function(...) {
    for (activity in list(...)) p$activities[[activity$id]] <- activity
  }
  p$change <- function(id, ...) {
    p$activities[[id]] <- utils::modifyList(p$activities[[id]], list(...), keep.null = TRUE)
  }
  p$paths <- function(operation) p$log$path[p$log$operation == operation]
  p$count <- function(operation = NULL) {
    if (is.null(operation)) nrow(p$log) else sum(p$log$operation == operation)
  }

  local_of <- function(a) garmin_clock(a$start, -5 * 3600)
  dates_between <- function(dates, start, end) sort(dates[dates >= start & dates <= end])
  p$ordinary <- function(request) {
    path <- request$path
    if (path == GARMIN_TOKEN_PATH) {
      p$tokens <- p$tokens + 1L
      issued <- as.POSIXct(time$wall, origin = "1970-01-01")
      return(respond(fake_token(p$tokens, issued = issued), type = "text/plain"))
    }
    ends <- regmatches(path, gregexpr("[0-9]{4}-[0-9]{2}-[0-9]{2}", path))[[1]]
    range <- if (length(ends) == 2) ends else c(request$query$startDate, request$query$endDate)
    switch(request$operation,
      activity_list = {
        starts <- vapply(p$activities, local_of, "")
        days <- substr(starts, 1, 10)
        found <- p$activities[order(starts)][
          sort(starts, index.return = FALSE) >= range[1] &
            substr(sort(starts), 1, 10) <= range[2]
        ]
        found <- utils::head(utils::tail(found, max(0, length(found) - request$query$start)),
                             request$query$limit)
        respond(json_list(vapply(found, function(a) {
          json_object(
            activityId = a$id, activityName = quoted(a$name),
            activityType.typeKey = quoted(a$type), startTimeGMT = quoted(garmin_clock(a$start)),
            startTimeLocal = quoted(local_of(a)), duration = format(a$elapsed),
            elapsedDuration = format(a$elapsed), distance = format(a$distance),
            startLatitude = "48.123456", ownerDisplayName = quoted("PRIVATE-MARKER-owner")
          )
        }, "")))
      },
      activity_detail = {
        a <- p$activities[[sub(".*/", "", path)]]
        if (is.null(a)) return(respond("PRIVATE-MARKER-body", 404L))
        respond(json_object(
          activityId = a$id, activityName = quoted(a$name), activityTypeDTO.typeKey = quoted(
            a$type
          ),
          summaryDTO.startTimeGMT = quoted(garmin_clock(a$start)),
          summaryDTO.startTimeLocal = quoted(local_of(a)), summaryDTO.duration = format(a$elapsed),
          summaryDTO.elapsedDuration = format(a$elapsed), summaryDTO.distance = format(a$distance),
          metadataDTO.manualActivity = if (a$manual) "true" else "false",
          metadataDTO.deviceId = quoted("PRIVATE-MARKER")
        ))
      },
      activity_file = {
        a <- p$activities[[sub(".*/", "", path)]]
        if (is.null(a) || !a$file) return(respond("PRIVATE-MARKER-body", 404L))
        or <- function(x, y) if (is.null(x)) y else x
        body <- charToRaw(paste(
          "PRIVATE-MARKER-binary", or(a$file_start, a$start), or(a$file_elapsed, a$elapsed),
          or(a$sport, "none"), a$heart_rate, or(a$refuse, "none")
        ))
        request$sink$write(body)
        request$sink$close(TRUE)
        list(status = 200L, headers = list("content-type" = "application/zip"), body = raw(),
             size = length(body))
      },
      daily_summary = respond(daily_page(vapply(
        dates_between(p$days$daily_summary, range[1], range[2]),
        function(day) daily_day(day, heartRate.restingValue = format(p$value)), ""
      ))),
      sleep_daily = respond(json_list(vapply(
        dates_between(p$days$sleep_daily, range[1], range[2]),
        function(day) json_object(calendarDate = quoted(day), sleepTimeSeconds = "28800"), ""
      ))),
      hrv_daily = respond(sprintf('{"hrvSummaries":%s}', json_list(vapply(
        dates_between(p$days$hrv_daily, range[1], range[2]),
        function(day) json_object(calendarDate = quoted(day), lastNightAvg = "55"), ""
      )))),
      weight = respond(json_list(vapply(
        dates_between(p$days$weight, range[1], range[2]),
        function(day) {
          at <- as.numeric(as.POSIXct(day, tz = "UTC")) + 12 * 3600
          json_object(calendarDate = quoted(day), timestampGMT = sprintf("%.0f", at * 1000),
                      weight = "70000")
        }, ""
      ))),
      stop("Unexpected operation")
    )
  }

  p$send <- function(request) {
    query <- request$query
    p$log <- rbind(p$log, data.frame(
      operation = request$operation, path = request$path, at = time$wall,
      timeout = request$timeout, offset = c(query$start, NA)[1],
      from = c(query$startDate, NA)[1], to = c(query$endDate, NA)[1]
    ))
    time$pass(p$latency)
    p$noticing({
      answer <- p$answer(request, nrow(p$log))
      if (is.null(answer)) answer <- p$ordinary(request)
      if (inherits(answer, "condition")) stop(answer)
      answer
    })
  }
  # For what a test does in the middle of an execution. A mistake of the test, or an expectation
  # that fails there, is kept for unexpected().
  p$noticing <- function(code) {
    tryCatch(code, error = function(e) {
      if (!inherits(e, c("garmin_error", "ingest_error", "sync_stop", "invented"))) p$problem <- e
      stop(e)
    })
  }
  p
}

# Stands in for the Node process: a recording as the real decoder reports it, with the times,
# sport and heart rate that the invented file states.
synthetic_decoder <- function(file, timeout_seconds, policy = NULL) {
  stated <- strsplit(readChar(file, 1000, useBytes = TRUE), " ")[[1]]
  if (stated[6] != "none") {
    return(list(error = stated[6]))
  }
  decoded <- decoded_file("a.zip")
  blocks <- decoded$report$recording$blocks
  fit <- function(seconds) if (seconds > 1e6) seconds - FIT_EPOCH else seconds
  move <- fit(as.numeric(stated[2])) - blocks$laps$fields$start_time$values[1]
  blocks$laps$fields$start_time$values <- blocks$laps$fields$start_time$values + move
  blocks$laps$fields$timestamp$values <- blocks$laps$fields$timestamp$values + move
  blocks$samples$fields$timestamp$values <- blocks$samples$fields$timestamp$values + move
  blocks$timer_events$fields$timestamp$values <-
    blocks$timer_events$fields$timestamp$values + move
  elapsed <- as.numeric(stated[3])
  blocks$laps$fields$total_elapsed_time$values[2] <- round((elapsed - 2) * 1000)
  sport <- if (stated[4] == "none") 0 else as.numeric(stated[4])
  blocks$samples$fields$activity_type$values[1:5] <- sport
  blocks$samples$fields$heart_rate$values[1] <- as.numeric(stated[5])
  decoded$report$recording$blocks <- blocks
  decoded
}

# An unknown error in the middle of a request that a test wants.
invented_break <- function() {
  stop(structure(class = c("invented", "error", "condition"), list(message = "", call = NULL)))
}
# The coordinator turns an unknown error into a state. A test must not miss any other.
unexpected <- function(problem) {
  if (inherits(problem, "expectation")) testthat::exp_signal(problem)
  if (!is.null(problem)) stop(problem)
}

# A database, a provider and a clock. `run(mode)` is one execution, as the command starts it.
local_sync <- function(env = parent.frame(), settings = list(history_start = "2030-01-01"),
                       now = SYNC_NOW, store = local_store(env), base = local_base(env)) {
  time <- local_sync_clock(env, now)
  s <- list2env(store)
  s$time <- time
  s$provider <- fake_provider(time)
  s$base <- base
  s$key_file <- local_key_file(env = env)
  s$settings <- settings
  s$decode <- synthetic_decoder
  s$decoder_available <- TRUE
  s$open_client <- function(limit, clock) {
    garmin_client(
      garmin_settings(s$key_file), file.path(backend_root, ".."), send = s$provider$send,
      clock = function() as.POSIXct(clock$now(), origin = "1970-01-01"), limit = limit
    )
  }
  s$run <- function(mode = "full", ...) {
    s$provider$problem <- NULL
    result <- synchronize(
      s$path, definitions_dir, sync_settings(s$settings), list(mode = mode, ...), s$open_client,
      time$clock, decode = function(...) s$provider$noticing(s$decode(...)),
      check_decoder = function() s$decoder_available, base = s$base,
      source_root = file.path(backend_root, ".."), use = s$use
    )
    unexpected(s$provider$problem)
    result
  }
  # Own the synchronization without running anything, to look at single steps. The steps must not
  # end it. Else the expectations after that would silently not run.
  s$own <- function(fn, mode = "full", settings = s$settings) {
    problem <- NULL
    result <- with_coordinator(s$path, sync_settings(settings), mode, function(sync) {
      sync$rules <- load_rules(definitions_dir)
      sync$recording_rules <- load_recording_rules(definitions_dir)
      sync$open_client <- s$open_client
      sync$decode <- s$decode
      sync$check_decoder <- function() s$decoder_available
      sync$operations <- unlist(SYNC_DOMAINS, use.names = FALSE)
      sync$workloads <- SYNC_WORKLOADS[[mode]]
      sync$today <- local_day(time$clock)
      tryCatch(fn(sync), error = function(e) {
        problem <<- e # nolint: assignment_linter.
        stop(e)
      })
    }, time$clock, s$base, file.path(backend_root, ".."), use = s$use)
    unexpected(problem)
    result
  }
  s
}

# One running item, which is what a request needs. Returns a function that sends one request
# through the gate and gives "sent" or the reason why it was refused.
requester <- function(sync, provider) {
  ingest_transaction(sync$con, function() {
    id <- add_window(sync, "daily_summary", c("2030-06-01", "2030-06-02"), "incremental")
    # Many executions that do nothing with the item are not what is tested here.
    db_execute(sync$con, "UPDATE sync_work SET attempts = 0 WHERE work_id = ?", id)
    sync$work <- work <- as.list(
      db_query(sync$con, "SELECT * FROM sync_work WHERE work_id = ?", id)
    )
    start_work(sync, work)
  })
  send <- request_gate(sync)(provider$send)
  function(category = "json") {
    request <- switch(category,
      json = list(operation = "daily_summary", path = "/usersummary-service/v2/dailysummaries",
                  query = list(startDate = "2030-06-01", endDate = "2030-06-02")),
      token = list(operation = "token_exchange", path = GARMIN_TOKEN_PATH),
      file = list(operation = "activity_file", path = "/download-service/files/activity/1",
                  sink = list(write = function(x) NULL, close = function(x) NULL))
    )
    tryCatch(
      {
        send(c(request, timeout = 999))
        "sent"
      },
      sync_stop = function(e) e$reason, garmin_error = function(e) e$category
    )
  }
}

# Every request that reached the provider was counted before, and none was counted twice.
expect_accounted <- function(s) {
  counted <- requests_table(s)
  testthat::expect_equal(counted$operation, s$provider$log$operation)
  testthat::expect_true(all(counted$counted_at <= s$provider$log$at + 1e-6))
}

# What must hold after any execution, checked with plain SQL.
expect_sound_sync <- function(s) {
  none <- function(query) testthat::expect_equal(nrow(sql(s, query)), 0, info = query)
  expect_sound_recordings(s)
  none("SELECT * FROM pragma_foreign_key_check")
  testthat::expect_equal(sql(s, "PRAGMA integrity_check")[[1]], "ok")
  none("SELECT * FROM sync_work WHERE state = 'running'")
  none("SELECT * FROM meta_ingestion_batches WHERE state = 'running'")
  # Nothing waits for something that will not happen.
  none("SELECT * FROM sync_work w JOIN sync_work p ON p.work_id = w.depends_on
        WHERE w.state = 'pending' AND p.state IN ('failed', 'review', 'cancelled')")
  # A day counts as complete only if some window with that day was read to its end. Items that
  # are done are kept for 30 days.
  since <- utc_text(s$time$wall - (SYNC_LOG_DAYS - 1) * DAY)
  none(sprintf("SELECT * FROM sync_coverage c WHERE completed_at > '%s' AND NOT EXISTS (
          SELECT 1 FROM sync_work w WHERE w.operation = c.operation AND w.state = 'completed'
            AND c.local_date BETWEEN w.window_start AND w.window_end)", since))
  # Every recording in use was accepted for this file.
  none("SELECT * FROM core_activity_recordings c WHERE NOT EXISTS (
          SELECT 1 FROM core_recording_checks k WHERE k.raw_revision_id = c.raw_revision_id
            AND k.outcome IN ('verified', 'partially_verified'))")
  testthat::expect_equal(workspaces_in(s$base), character())
}

work_table <- function(s, where = "1") {
  sql(s, "SELECT work_id AS id, kind, operation, identity_key AS key, window_start, window_end,
            workload, state, reason, attempts, depends_on
          FROM sync_work WHERE %s ORDER BY work_id", where)
}
requests_table <- function(s) sql(s, "SELECT * FROM sync_requests ORDER BY request_id")
recording_state <- function(s) sql(s, "SELECT * FROM core_recording_states ORDER BY identity_key")

counted <- function(s) sql(s, "SELECT category, outcome, http_status AS status FROM sync_requests")
only_daily <- function(s, ...) s$run("incremental", domains = "daily", ...)

# Another value for one constant of the code, until the end of the test.
local_constant <- function(name, value, env = parent.frame()) {
  original <- get(name, globalenv())
  assign(name, value, globalenv())
  do.call(on.exit, list(bquote(assign(.(name), .(original), globalenv())), add = TRUE), envir = env)
}

sync_state <- function(s) {
  sync_status(s$con, list(settings = sync_settings(s$settings)), s$time$clock)
}
coverage <- function(s, operation, day) {
  as.list(sql(s, "SELECT * FROM sync_coverage WHERE operation = '%s' AND local_date = '%s'",
              operation, day))
}
# Several activities on the same day, a minute apart.
crowded_day <- function(s, day, ids) {
  for (id in ids) {
    s$provider$add(invented_activity(
      id, garmin_clock(
        as.numeric(as.POSIXct(paste(day, "12:00:00"), tz = "UTC")) + 60 * (id - ids[1])
      ),
      file = FALSE
    ))
  }
}

# Another connection to a database that exists already.
open_store <- function(path, env = parent.frame()) {
  con <- open_database(path)
  do.call(on.exit, list(bquote(DBI::dbDisconnect(.(con))), add = TRUE, after = FALSE), envir = env)
  list(con = con, path = path, rules = load_rules(definitions_dir), source_id = 1L)
}

# Everything that a synchronization is for, without its own identifiers and times. Two databases
# with the same content are the same for the owner.
sync_content <- function(s) {
  measured <- function(table) {
    values <- sql(s, "SELECT o.identity_key, t.* FROM %s t
      JOIN core_observations o USING (observation_id)
      ORDER BY 1, 2, 3, 4", table)
    values[setdiff(names(values), c("observation_id", "raw_revision_id", "pipeline_version_id",
                                    "current_version_id"))]
  }
  list(
    raw = sql(s, "SELECT operation, identity_key, revision_number, change_cause, payload_sha256
      FROM raw_records JOIN raw_record_revisions USING (raw_record_id) ORDER BY 1, 2, 3"),
    blocks = sql(s, "SELECT block_kind, content_sha256 FROM raw_sample_blocks ORDER BY 1, 2"),
    canonical = lapply(
      c("core_activities", "core_daily_health", "core_sleep_sessions", "core_body_measurements",
        "core_activity_samples", "core_activity_laps"), measured
    ),
    recordings = sql(s, "SELECT identity_key, outcome, outdated,
        used_revision_id IS NOT NULL AS used
      FROM core_recording_states ORDER BY 1"),
    coverage = sql(s, "SELECT operation, local_date, outcome, reason, records,
        completed_at IS NOT NULL AS done FROM sync_coverage ORDER BY 1, 2"),
    open = sql(s, "SELECT kind, operation, state, reason FROM sync_work WHERE state <> 'completed'
      ORDER BY 1, 2, 3")
  )
}

# The small story that is interrupted in the tests of Gate 8.
add_story <- function(s) {
  s$provider$add(invented_activity(1, "2030-06-14 12:00:00"))
  s$provider$days$daily_summary <- "2030-06-14"
  s$provider$days$weight <- "2030-06-13"
}

# ---- For the tests of what reviews found -------------------------------------------------

answer_with <- function(s, operation, status, when = function(request) TRUE, ...) {
  s$provider$answer <- function(request, number) {
    if (request$operation == operation && when(request)) respond("", status, ...)
  }
}
# The first and the last day of a request. Some operations have them in the path.
days_of <- function(request) {
  days <- regmatches(request$path, gregexpr("[0-9]{4}-[0-9]{2}-[0-9]{2}", request$path))[[1]]
  if (length(days) == 2) days else c(request$query$startDate, request$query$endDate)
}
first_day <- function(request) days_of(request)[1]
activity_of <- function(request) sub(".*/", "", request$path)
activities_every <- function(s, days, n, ...) {
  for (i in seq_len(n)) {
    s$provider$add(invented_activity(i, garmin_clock(SYNC_NOW - i * days * DAY), ...))
  }
}

# Executions two hours apart, until one is not stopped by the limit of requests. The last result.
run_to_end <- function(s, ...) {
  for (i in 1:5) {
    result <- s$run(...)
    if (!identical(result$reason, "budget")) break
    s$time$pass(2 * 3600)
  }
  result
}
