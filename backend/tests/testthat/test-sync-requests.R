# Gate 3: every physical attempt is counted before it is sent, and the limits hold, also across
# executions and when the clock is wrong.

test_that("G3.1 to G3.7 every kind of attempt is counted, and nothing goes around the gate", {
  s <- local_sync()
  for (id in 1:25) {
    s$provider$add(invented_activity(id, sprintf("2030-06-%02d 10:00:00", 3 + id %% 12)))
  }
  failed_once <- FALSE
  s$provider$answer <- function(request, number) {
    if (request$operation == "sleep_daily" && !failed_once) {
      failed_once <<- TRUE # nolint: assignment_linter.
      respond("", 503L)
    }
  }
  s$run()
  expect_accounted(s)
  found <- requests_table(s)
  # Three pages for 25 activities: 20, 5 and the empty one that proves the end.
  first <- s$provider$log
  first <- first[first$operation == "activity_list" & first$from == "2030-06-02", ]
  expect_equal(first$offset, c("0", "20", "25"))
  expect_equal(
    found$outcome[found$operation == "sleep_daily"][1:2], c("provider_unavailable", "ok")
  )
  expect_equal(found$category[1], "token")
  expect_equal(nrow(found), 50)
  expect_equal(sql(s, "SELECT count(*) AS n FROM sync_requests WHERE run_id = 1")$n, nrow(found))
  # The next execution has enough requests left to reach the limit for files.
  s$time$pass(2 * 3600)
  s$run()
  expect_accounted(s)
  expect_equal(
    sql(s, "SELECT count(*) AS n FROM sync_requests WHERE run_id = 2 AND category = 'file'")$n, 10
  )
  # Without the gate there is no client: it is the only place where one is made.
  code <- unlist(
    lapply(list.files(file.path(backend_root, "R", "sync"), full.names = TRUE), readLines)
  )
  expect_length(grep("garmin_send|httr2|curl", code), 0)
  expect_length(grep("^[^#]*garmin_client[(]", code), 1)
})

test_that("G3.8 the limits of one execution are exact, and include tokens and files", {
  s <- local_sync()
  s$own(settings = list(run_requests = 6, run_files = 2, run_tokens = 1), function(sync) {
    request <- requester(sync, s$provider)
    expect_equal(request("token"), "sent")
    expect_equal(request("token"), "budget")
    expect_equal(c(request("file"), request("file"), request("file")), c("sent", "sent", "budget"))
    expect_equal(c(request(), request(), request(), request()), c("sent", "sent", "sent", "budget"))
    expect_equal(c(request("token"), request("file")), c("budget", "budget"))
  })
  expect_equal(s$provider$count(), 6)
  expect_accounted(s)
})

test_that("G3.8 the approved ceilings are the defaults", {
  settings <- sync_settings()
  expect_equal(
    unlist(settings[1:9], use.names = FALSE), c(50, 75, 250, 10, 15, 50, 2, 4, 8)
  )
  expect_equal(
    unlist(settings[c("json_interval", "file_interval", "token_interval")], use.names = FALSE), c(
      1, 3, 10
    )
  )
  expect_equal(
    unlist(settings[c("json_attempts", "file_attempts", "first_backoff", "longest_backoff",
                      "rate_limit_cooldown")], use.names = FALSE), c(3, 2, 2, 60, 900)
  )
  expect_equal(
    unlist(settings[c("json_timeout", "token_timeout", "file_timeout", "decoder_timeout",
                      "incremental_seconds", "backfill_seconds", "shutdown_seconds",
                      "heartbeat_seconds", "lease_seconds")], use.names = FALSE),
    c(30, 30, 120, 60, 600, 1800, 30, 10, 180)
  )
  expect_equal(SYNC_SHARES$during[c("incremental", "backfill", "reconciliation")],
               c(incremental = 70, backfill = 20, reconciliation = 10))
  expect_equal(SYNC_SHARES$after, c(incremental = 70, reconciliation = 30))
})

test_that("G3.9 to G3.12 and G3.14 rolling limits are exact and survive a restart", {
  s <- local_sync()
  small <- list(
    run_requests = 2, hour_requests = 3, day_requests = 5, run_tokens = 1, hour_tokens = 1,
    day_tokens = 2, run_files = 1, hour_files = 1, day_files = 2
  )
  spend <- function(...) {
    result <- NULL
    s$own(settings = small, function(sync) {
      request <- requester(sync, s$provider)
      result <<- vapply(c(...), request, "") # nolint: assignment_linter.
    })
    unname(result)
  }
  s$provider$latency <- 0
  start <- s$time$wall
  expect_equal(spend("token", "file"), c("sent", "sent"))
  # A new execution has its own small limit, but the hour goes on.
  expect_equal(spend("token"), "budget")
  expect_equal(spend("file"), "budget")
  expect_equal(spend("json", "json"), c("sent", "budget"))
  # The first attempt stops counting exactly one hour after it was made, and not before.
  first <- requests_table(s)$counted_at[1]
  s$time$pass(first + 3600 - 0.001 - s$time$wall)
  expect_equal(spend("json"), "budget")
  s$time$pass(first + 3600 - s$time$wall)
  expect_equal(spend("json", "json"), c("sent", "budget"))
  # The same for the day: five in all, two of them tokens and two files.
  s$time$pass(3600)
  expect_equal(spend("token"), "sent")
  expect_equal(spend("json"), "budget")
  s$time$pass(3600)
  expect_equal(spend("json"), "budget")
  s$time$pass(first + DAY - 0.001 - s$time$wall)
  expect_equal(spend("json"), "budget")
  s$time$pass(first + DAY - s$time$wall)
  expect_equal(spend("json", "json"), c("sent", "budget"))
  expect_accounted(s)
})

test_that("G3.13 changing the category never shortens a wait, also not after a restart", {
  s <- local_sync()
  s$provider$latency <- 0
  send <- function(...) {
    s$own(function(sync) {
      request <- requester(sync, s$provider)
      for (category in c(...)) expect_equal(request(category), "sent")
    })
  }
  send("json", "json", "file", "json", "token", "json", "file", "file", "token")
  # The longer interval of each pair of neighbours.
  gaps <- diff(s$provider$log$at)
  expect_equal(gaps, c(1, 3, 3, 10, 10, 3, 3, 10))
  s$time$pass(4)
  send("json")
  expect_equal(diff(utils::tail(s$provider$log$at, 2)), 10)
})

test_that("G3.15, G3.16 an attempt without an answer stays counted as unknown", {
  s <- local_sync()
  s$provider$answer <- function(request, number) {
    if (number == 2) invented_break()
  }
  outcome <- only_daily(s)
  expect_equal(outcome[1:2], list(state = "failed", reason = "internal_error"))
  expect_equal(counted(s)$outcome, c("ok", "unknown"))
  expect_accounted(s)
  s$own(function(sync) expect_equal(request_capacity(sync)$token, 2))
  s$own(settings = list(hour_requests = 2, run_requests = 2), function(sync) {
    expect_equal(request_capacity(sync)$json, 0)
  })
})

test_that("G3.17 a clock that is set back or forward releases nothing", {
  for (jump in c(-2 * DAY, -1800, 2 * DAY, 1800)) {
    s <- local_sync()
    s$own(settings = list(run_requests = 2, hour_requests = 2), function(sync) {
      request <- requester(sync, s$provider)
      expect_equal(c(request(), request()), c("sent", "sent"))
    })
    s$time$wall <- s$time$wall + jump # and the uptime goes on as before
    s$time$pass(100)
    s$own(settings = list(run_requests = 2, hour_requests = 2), function(sync) {
      expect_equal(request_capacity(sync)$json, 0, info = jump)
      # What is left of the hour is as long as it really is.
      s$time$pass(3600 - 100 - 3)
      expect_equal(request_capacity(sync)$json, 0, info = jump)
      s$time$pass(4)
      expect_equal(request_capacity(sync)$json, 2, info = jump)
    })
  }
})

test_that("G3.17 after a restart of the computer, attempts in the future count as made now", {
  s <- local_sync()
  s$own(function(sync) requester(sync, s$provider)())
  s$time$wall <- s$time$wall - 5 * DAY
  s$time$up <- 10
  s$time$boot <- "second start"
  s$own(function(sync) {
    expect_equal(requests_table(s)$counted_at - s$time$wall, 0)
    # When it was sent is history and is not changed.
    expect_equal(requests_table(s)$dispatched_at, utc_text(SYNC_NOW))
  })
  # The lease of the crashed owner cannot lie further ahead than a lease is long.
  DBI::dbExecute(s$con, "UPDATE sync_coordinator SET held = 1, expires_at = ?",
                 params = list(s$time$wall + 10 * DAY))
  expect_equal(s$own(identity)$reason, "lease_held")
  s$time$pass(180)
  expect_equal(s$own(identity)$state, "finished")
})

test_that("G3.17 the time a computer sleeps counts as time", {
  s <- local_sync()
  s$own(settings = list(incremental_seconds = 300), mode = "incremental", function(sync) {
    s$time$pass(200)
    expect_equal(time_left(sync), 70)
  })
  first <- computer_uptime()
  Sys.sleep(0.2)
  expect_gt(computer_uptime() - first, 0.15)
  expect_lt(computer_uptime() - first, 5)
})

test_that("G3.18 limits that are missing their meaning or above the ceiling are refused", {
  refused <- function(...) expect_error(sync_settings(list(...)), class = "superset_config_error")
  refused(run_requests = 51)
  refused(hour_requests = 76)
  refused(day_requests = 251)
  refused(run_files = 11)
  refused(hour_files = 16)
  refused(day_files = 51)
  refused(run_requests = 0)
  refused(run_requests = -5)
  refused(run_requests = 1.5)
  refused(run_requests = "50")
  refused(run_requests = NULL, unknown = 1)
  refused(hour_requests = 40) # below the 50 of one run
  refused(json_interval = 0)
  refused(lease_seconds = 100)
  refused(json_attempts = 4)
  refused(rate_limit_cooldown = 60)
  refused(history_start = "2030-02-30")
  refused(history_start = "1800-01-01")
  refused(first_backoff = 30, longest_backoff = 10)
  error <- refused(run_files = 987654)
  expect_no_match(conditionMessage(error), "987654")
  expect_error(sync_settings(list(5)), class = "superset_config_error")
  expect_equal(sync_settings(list(run_requests = 10))$run_requests, 10)
})

test_that("G3.19 and G3.20 a used up budget suspends the run, and the next one goes on", {
  s <- local_sync(settings = list(history_start = "2030-01-01", run_requests = 7))
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
  outcome <- s$run()
  expect_equal(outcome[1:2], list(state = "suspended", reason = "budget"))
  expect_equal(s$provider$count(), 7)
  expect_gt(sql(s, "SELECT count(*) AS n FROM sync_work WHERE state = 'pending'")$n, 0)
  expect_equal(sql(s, "SELECT max(attempts) AS n FROM sync_work")$n, 0)
  for (i in 1:20) {
    outcome <- s$run()
    if (outcome$state == "finished" || outcome$reason != "budget") break
    s$time$pass(3 * 3600)
  }
  expect_equal(outcome$state, "finished")
  expect_equal(recording_state(s)$outcome, "partially_verified")
  expect_accounted(s)
  expect_sound_sync(s)
})

test_that("G3.11 without room for files, other work goes on", {
  s <- local_sync(settings = list(history_start = "2030-05-01", run_files = 1))
  for (id in 1:3) s$provider$add(invented_activity(id, sprintf("2030-06-1%d 10:00:00", id)))
  outcome <- s$run()
  expect_equal(outcome[1:2], list(state = "suspended", reason = "budget"))
  expect_equal(s$provider$count("activity_file"), 1)
  expect_equal(s$provider$count("activity_detail"), 3)
  # Everything that is not a file is done.
  expect_equal(unique(work_table(s, "state <> 'completed'")$kind), "recording")
})
