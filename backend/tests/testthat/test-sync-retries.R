# Gate 4: what is tried again, how often and when, and how an execution ends in time.

again_and_again <- function(...) {
  function(request, number) if (request$operation != "token_exchange") respond("no", ...)
}

test_that("G4.1, G4.5, G4.7 and G4.8 a passing problem is tried three times with growing waits", {
  for (status in c(502L, 503L, 504L)) {
    for (chance in c(0, 1)) {
      s <- local_sync()
      s$time$clock$random <- function() chance
      s$provider$answer <- again_and_again(status)
      expect_equal(only_daily(s)$state, "finished")
      expect_equal(s$provider$count("daily_summary"), 3)
      # 2 and 4 seconds, and up to half as much again.
      waits <- diff(s$provider$log$at)[2:3] - s$provider$latency
      expect_equal(waits, c(2, 4) * (1 + chance / 2), tolerance = 1e-6)
      found <- work_table(s)
      expect_equal(c(found$state, found$reason), c("pending", "provider_unavailable"))
      expect_equal(found$attempts, 1)
    }
  }
  settings <- list(settings = sync_settings(), clock = list(random = function() 1))
  expect_equal(
    vapply(1:9, function(n) backoff(settings, n), 0), c(3, 6, 12, 24, 48, 60, 60, 60, 60)
  )
  settings$clock$random <- function() 0
  expect_equal(vapply(1:7, function(n) backoff(settings, n), 0), c(2, 4, 8, 16, 32, 60, 60))
})

test_that("G4.1 lost connections and timeouts are repeated too", {
  for (category in c("network_failure", "timeout")) {
    s <- local_sync()
    s$provider$answer <- function(request, number) {
      if (number %in% 2:3) garmin_error(category, request$operation)
    }
    only_daily(s)
    expect_equal(counted(s)$outcome, c("ok", category, category, "ok"))
    expect_equal(work_table(s, "kind = 'window'")$state, "completed")
  }
})

test_that("G4.2 a lasting problem is asked once and not again by itself", {
  cases <- list(
    list(400L, "invalid_request", "failed"), list(403L, "authorization_denied", "failed"),
    list(404L, "not_found", "failed"), list(302L, "invalid_response", "review"),
    list(200L, "invalid_input", "review")
  )
  for (case in cases) {
    s <- local_sync()
    s$provider$answer <- again_and_again(case[[1]])
    only_daily(s)
    expect_equal(s$provider$count("daily_summary"), 1, info = case[[2]])
    found <- work_table(s)
    expect_equal(c(found$state, found$reason), c(case[[3]], case[[2]]))
    only_daily(s)
    expect_equal(s$provider$count("daily_summary"), 1, info = case[[2]])
  }
  # Garmin's own "unexpected" error is not known to pass, so there is one attempt in this run.
  s <- local_sync()
  s$provider$answer <- again_and_again(500L)
  only_daily(s)
  expect_equal(s$provider$count("daily_summary"), 1)
})

test_that("G4.3 a refused key is never tried again by itself", {
  s <- local_sync()
  s$provider$answer <- function(request, number) respond("PRIVATE", 401L)
  expect_equal(s$run()[1:2], list(state = "failed", reason = "authentication_failed"))
  expect_equal(s$provider$log$operation, "token_exchange")
  # Also not by a new process, until the owner says so.
  s$time$pass(DAY)
  expect_equal(s$run()$reason, "authentication_failed")
  expect_equal(s$provider$count(), 1)
  s$provider$answer <- function(request, number) NULL
  expect_equal(s$run(retry = TRUE)$state, "finished")
  expect_accounted(s)
})

test_that("G4.3 a token exchange that fails otherwise is not repeated in the same run", {
  for (status in c(500L, 503L)) {
    s <- local_sync()
    s$provider$answer <- function(request, number) respond("", status)
    expect_equal(s$run()[1:2], list(state = "suspended", reason = "provider_unavailable"))
    expect_equal(s$provider$count(), 1)
    # That was not the fault of the item.
    expect_equal(max(work_table(s)$attempts), 0)
  }
})

test_that("G4.4 a revoked token is replaced once, and no attempt is added to the three", {
  s <- local_sync()
  s$provider$answer <- function(request, number) if (number == 2) respond("", 401L)
  only_daily(s)
  expect_equal(s$provider$log$operation, c("token_exchange", "daily_summary")[c(1, 2, 1, 2)])
  expect_equal(work_table(s, "kind = 'window'")$state, "completed")

  # Two server problems and then a revoked token: the three attempts are used up.
  s <- local_sync()
  s$provider$answer <- function(request, number) {
    if (request$operation != "token_exchange") respond("", if (number == 4) 401L else 503L)
  }
  only_daily(s)
  expect_equal(s$provider$count("daily_summary"), 3)
  expect_equal(s$provider$tokens, 1)

  # Refused with a new token as well: the key is the problem.
  s <- local_sync()
  s$provider$answer <- again_and_again(401L)
  expect_equal(s$run()$reason, "authentication_failed")
  expect_equal(s$provider$log$operation, c("token_exchange", "activity_list")[c(1, 2, 1, 2)])
})

test_that("G4.6 a file is tried twice", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
  s$provider$answer <- function(request, number) {
    if (request$operation == "activity_file") respond("", 503L)
  }
  s$run("incremental")
  expect_equal(s$provider$count("activity_file"), 2)
  expect_equal(workspaces_in(s$base), character())
})

test_that("G4.9, G4.10 and G4.12 to G4.14 a time that Garmin asks for is given, across runs", {
  at <- format(
    as.POSIXct(SYNC_NOW + 7200, origin = "1970-01-01"), "%a, %d %b %Y %H:%M:%S GMT", tz = "UTC"
  )
  for (header in c("7190", at)) {
    s <- local_sync()
    s$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
    s$provider$answer <- function(request, number) {
      if (number == 2) respond("", 429L, `retry-after` = header)
    }
    expect_equal(s$run()[1:2], list(state = "suspended", reason = "cooldown"))
    # It did not wait two hours for nothing.
    expect_lt(sql(s, "SELECT elapsed_s FROM sync_runs")$elapsed_s, 60)
    until <- sql(s, "SELECT cooldown_until FROM sync_coordinator")[[1]]
    expect_lt(abs(until - SYNC_NOW - 7200), 5)
    # No other category either, and no new process, until the time is over.
    s$own(function(sync) {
      request <- requester(sync, s$provider)
      expect_equal(c(request("json"), request("file"), request("token")), rep("cooldown", 3))
    })
    s$time$pass(until - s$time$wall - 61)
    expect_equal(s$run()$reason, "cooldown")
    expect_equal(s$provider$count(), 2)
    s$time$pass(61)
    expect_equal(s$run()$state, "finished")
    expect_gte(s$provider$log$at[3], until)
    expect_accounted(s)
  }
})

test_that("G4.9 a short time is waited for in the same run, also with a server problem", {
  for (status in c(429L, 503L)) {
    s <- local_sync()
    s$provider$answer <- function(request, number) {
      if (number == 2) respond("", status, `retry-after` = "45")
    }
    expect_equal(only_daily(s)$state, "finished")
    expect_equal(s$provider$count("daily_summary"), 2)
    expect_gte(diff(s$provider$log$at)[2], 45)
  }
})

test_that("G4.11 without a usable time a rate limit means 15 minutes", {
  past <- "Mon, 07 Jan 2030 00:00:00 GMT"
  for (header in c("", "soon", "-5", "1e3", "0", past, "99999999999", "5 seconds")) {
    s <- local_sync()
    s$provider$answer <- function(request, number) {
      if (number == 2) respond("", 429L, `retry-after` = header)
    }
    only_daily(s)
    owner <- sql(s, "SELECT cooldown_until - cooldown_set_at AS seconds, cooldown_reason AS reason
      FROM sync_coordinator")
    expect_equal(owner, data.frame(seconds = 900, reason = "rate_limited"), info = header)
    expect_equal(s$provider$count(), 2)
  }
  # A year is not meant seriously, but a long time is still respected.
  s <- local_sync()
  s$provider$answer <- function(request, number) {
    if (number == 2) respond("", 429L, `retry-after` = "31536000")
  }
  only_daily(s)
  expect_equal(
    sql(s, "SELECT cooldown_until - cooldown_set_at AS s FROM sync_coordinator")$s, 30 * DAY
  )
})

test_that("G4.13 a cooldown is never shortened by a later answer", {
  s <- local_sync()
  s$own(function(sync) {
    set <- function(seconds) {
      ingest_transaction(sync$con, function() {
        start_cooldown(
          sync, garmin_error("rate_limited", retry_after_seconds = seconds), s$time$wall
        )
      })
      cooldown_left(sync, s$time$wall)
    }
    expect_equal(c(set(5000), set(30), set(NA), set(6000)), c(5000, 5000, 5000, 6000))
  })
})

test_that("G4.15 each operation has its own deadline", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
  decoder_seconds <- NULL
  s$decode <- function(file, seconds, ...) {
    decoder_seconds <<- seconds # nolint: assignment_linter.
    synthetic_decoder(file, seconds, ...)
  }
  s$run()
  allowed <- unique(s$provider$log[c("operation", "timeout")])
  expect_equal(allowed$timeout[allowed$operation == "activity_file"], 120)
  expect_equal(unique(allowed$timeout[allowed$operation != "activity_file"]), 30)
  expect_equal(decoder_seconds, 60)
})

test_that("G4.16, G4.17 and G4.20 nothing starts that could not end in time", {
  s <- local_sync(settings = list(history_start = "2020-01-01"))
  s$provider$latency <- 28
  outcome <- s$run()
  expect_equal(outcome[1:2], list(state = "suspended", reason = "deadline"))
  # 600 seconds, of which 30 are kept for the end and 30 are what a request may need.
  last <- max(s$provider$log$at) - SYNC_NOW
  expect_lte(last, 540)
  expect_gt(last, 540 - 40)
  expect_lte(sql(s, "SELECT elapsed_s FROM sync_runs")$elapsed_s, 570)
  expect_sound_sync(s)

  # Only a backfill gets 30 minutes. Shorter here, so that the limit of requests is not first.
  expect_equal(sync_settings()$backfill_seconds, 1800)
  t <- local_sync(settings = list(history_start = "2020-01-01", backfill_seconds = 1300))
  t$provider$latency <- 28
  expect_equal(t$run("backfill")$reason, "deadline")
  last <- max(t$provider$log$at) - SYNC_NOW
  expect_lte(last, 1240)
  expect_gt(last, 1200)
})

test_that("G4.16 waits count, and a file needs time for its decoding too", {
  s <- local_sync()
  s$own(mode = "incremental", function(sync) {
    request <- requester(sync, s$provider)
    pause(sync, 570 - 182)
    expect_equal(request("file"), "sent")
    # 180 seconds are needed, and less than that is left.
    expect_equal(c(request("file"), request("token")), c("deadline", "sent"))
    pause(sync, time_left(sync) - 30.9)
    expect_equal(request(), "sent")
    # There would be time for another request, but not after the wait that the pace demands.
    expect_gt(time_left(sync), 30)
    expect_equal(request(), "deadline")
  })
  expect_accounted(s)
})

test_that("G4.18 and G4.19 a decoder that takes too long loses no other work", {
  s <- local_sync()
  s$provider$add(
    invented_activity(1, "2030-06-14 10:00:00"), invented_activity(2, "2030-06-13 10:00:00")
  )
  slow <- 0
  s$decode <- function(file, seconds, ...) {
    slow <<- slow + 1 # nolint: assignment_linter.
    s$time$pass(seconds)
    list(error = "timeout")
  }
  expect_equal(s$run()$state, "finished")
  expect_equal(slow, 2)
  expect_lte(sql(s, "SELECT elapsed_s FROM sync_runs")$elapsed_s, 570)
  found <- work_table(s, "kind = 'recording'")
  expect_equal(found$state, c("pending", "pending"))
  expect_equal(found$reason, c("timeout", "timeout"))
  # The number of attempts has an end.
  for (i in 1:12) {
    s$time$pass(DAY)
    s$run("incremental")
  }
  expect_equal(slow, 10)
  expect_equal(work_table(s, "kind = 'recording'")$state, c("failed", "failed"))
  expect_sound_sync(s)
})

test_that("three failures in a row leave the provider alone for this run", {
  s <- local_sync()
  s$provider$answer <- again_and_again(503L)
  expect_equal(s$run()[1:2], list(state = "suspended", reason = "provider_unavailable"))
  expect_equal(s$provider$count(), 1 + 3 * 3)
})

test_that("the environment cannot redirect a request to a proxy", {
  request <- NULL
  local_mocked_bindings(
    req_perform_connection = function(req, ...) {
      request <<- req # nolint: assignment_linter.
      stop("not sent")
    }, .package = "httr2"
  )
  withr::local_envvar(https_proxy = "http://127.0.0.1:9", ALL_PROXY = "http://127.0.0.1:9")
  expect_error(garmin_send(list(
    operation = "weight", method = "GET", path = "/weight-service/x", query = list(),
    authorization = "Bearer x", accept = "application/json", timeout = 5
  )), class = "garmin_network_failure")
  expect_equal(request$options$proxy, "")
})
