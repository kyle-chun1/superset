# The rest of what later independent reviews of M2.5 found. See test-sync-review-second.R.

test_that("N-02 a changed clock does not decide whether the latest days were read", {
  for (jump in c(-30, -3600, 3600, -DAY)) {
    for (at in c(2, 4)) {
      s <- local_sync(settings = list(history_start = "2030-06-01"))
      s$provider$answer <- function(request, number) {
        if (number == at) s$time$wall <- s$time$wall + jump
        NULL
      }
      expect_true(is.na(s$run()$reason), info = paste(jump, at))
      expect_equal(sync_state(s)$last_success_at, utc_text(s$time$wall))
    }
  }
  # The clock was ahead and was corrected. What was read then is not from this execution.
  s <- local_sync(settings = list(history_start = "2030-06-01"))
  s$time$wall <- s$time$wall + 7200
  s$run()
  success <- sync_state(s)$last_success_at
  s$time$wall <- s$time$wall - 7200
  s$time$pass(1800)
  s$provider$answer <- function(request, number) {
    if (request$operation != "token_exchange") respond("", 503L)
  }
  s$run()
  s$time$pass(60)
  expect_equal(s$run()[1:2], list(state = "finished", reason = "recent_days_unread"))
  expect_equal(sync_state(s)$last_success_at, success)
})

test_that("N-02 all of the latest days count, not only the last one", {
  local_constant("SYNC_WINDOW_RECORDS", 40L)
  s <- local_sync(settings = list())
  for (day in 3:7) crowded_day(s, sprintf("2030-06-%02d", day), day * 100 + 1:15)
  # The window is divided. The newer half can be read, and the older one cannot.
  answer_with(s, "activity_list", 503L, function(request) {
    first_day(request) == "2030-06-02" && days_of(request)[2] < "2030-06-15"
  })
  # Only these, because the details would use up the budget first.
  expect_equal(s$run("incremental", domains = "activities")[1:2],
               list(state = "finished", reason = "recent_days_unread"))
  expect_equal(coverage(s, "activity_list", "2030-06-15")$outcome, "complete")
  expect_true(is.na(sync_state(s)$last_success_at))
})

test_that("N-03 only an execution that read the latest days of everything is a success", {
  s <- local_sync(settings = list(history_start = "2030-06-01"))
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00"),
                 invented_activity(2, "2030-06-13 10:00:00"))
  s$run()
  success <- sync_state(s)$last_success_at
  expect_equal(success, utc_text(s$time$wall))
  suppress(s, "activity", "id:2")
  for (request in list(
    list("backfill"), list("reconciliation"), list("local"), list("incremental", activities = "1"),
    list("incremental", activities = "2"), list("incremental", domains = "recordings"),
    list("incremental", domains = "sleep")
  )) {
    s$time$pass(DAY)
    result <- do.call(s$run, request)
    # Each did what it was asked for, and so it has no reason and ends with status 0.
    expect_equal(result$state, "finished")
    expect_equal(exit_status(result), 0L)
    expect_equal(sync_state(s)$last_success_at, success, info = paste(request, collapse = " "))
  }
  s$time$pass(DAY)
  s$run("incremental")
  success <- sync_state(s)$last_success_at
  expect_equal(success, utc_text(s$time$wall))
  # Executions are kept for 30 days. The last success is still known after that.
  answer_with(s, "sleep_daily", 503L)
  for (i in 1:3) {
    s$time$pass(35 * DAY)
    s$run("incremental")
  }
  expect_equal(sync_state(s)$last_success_at, success)
  expect_equal(count_rows(s, "sync_runs"), 2)
})

test_that("N-04 a success needs work without failures", {
  s <- local_sync(settings = list())
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
  answer_with(s, "activity_detail", 503L)
  result <- s$run()
  expect_equal(result$state, "finished")
  expect_true(is.na(result$reason))
  expect_equal(sync_state(s)$last_run$work_failed, 1)
  expect_true(is.na(sync_state(s)$last_success_at))
})

test_that("N-04 an invalid request for the latest days is made again on the next day", {
  s <- local_sync(settings = list())
  answer_with(s, "hrv_daily", 400L)
  expect_equal(s$run()$reason, "recent_days_unread")
  # Unlike a refusal of access, this can be a matter of these days only.
  expect_false(any(sync_state(s)$domains$refused))
  s$provider$answer <- function(request, number) NULL
  s$time$pass(DAY)
  expect_true(is.na(s$run()$reason))
  expect_equal(coverage(s, "hrv_daily", local_day(s$time$clock))$outcome, "complete")
})

test_that("N-04 an answer ends the row of refusals", {
  s <- local_sync(settings = list())
  activities_every(s, 1, 12, file = FALSE)
  answer_with(s, "activity_detail", 403L, function(request) {
    activity_of(request) %in% c("2", "4", "6", "8")
  })
  s$run()
  # All in one execution, although four were refused.
  expect_equal(s$provider$count("activity_detail"), 12)
})

test_that("N-04 the clock is corrected before an answer is noted, also between two heartbeats", {
  s <- local_sync(settings = list())
  s$provider$latency <- 0
  s$provider$answer <- function(request, number) {
    if (number == 1) {
      s$time$wall <- s$time$wall - 7000
      respond("", 429L, `retry-after` = "7200")
    }
  }
  # There is no token then.
  expect_equal(s$run()$reason, "provider_unavailable")
  s$time$pass(7100)
  expect_equal(s$run()$reason, "cooldown")
  expect_equal(s$provider$count(), 1)
  s$time$pass(101)
  s$run()
  expect_gt(s$provider$count(), 1)
})

test_that("N-04 a record outside of the window leaves empty days in doubt", {
  s <- local_sync(settings = list())
  s$provider$days$daily_summary <- c("2030-06-14", "2030-05-01")
  s$provider$answer <- function(request, number) {
    if (request$operation == "daily_summary") {
      request$query$startDate <- "2030-05-01"
      s$provider$ordinary(request)
    }
  }
  s$run()
  expect_equal(coverage(s, "daily_summary", "2030-06-14")$records, 1)
  day <- coverage(s, "daily_summary", "2030-06-12")
  expect_equal(day$outcome, "complete")
  expect_true(is.na(day$records))
})

test_that("N-04 the exit status tells a success from an execution that could not read something", {
  status <- function(state, reason = NA_character_) {
    exit_status(list(state = state, reason = reason))
  }
  expect_equal(exit_status(NULL), 0L)
  expect_equal(status("finished"), 0L)
  for (reason in c("recent_days_unread", "provider_refused", "decoder_missing")) {
    expect_equal(status("finished", reason), 1L)
  }
  expect_equal(status("failed", "internal_error"), 1L)
  expect_equal(status("refused", "already_running"), 1L)
  expect_equal(status("suspended", "budget"), 2L)
  expect_equal(status("cancelled", "owner_request"), 2L)
})

test_that("N-04 both times for an execution must leave room for a file", {
  for (name in c("incremental_seconds", "backfill_seconds")) {
    # 300 is allowed by itself, and so is 120.
    given <- stats::setNames(list(300, 120), c(name, "shutdown_seconds"))
    expect_error(sync_settings(given), "too short for a token and one file",
                 class = "superset_config_error")
  }
})

test_that("N-04 only the latest judgement of an answer decides whether it can be used", {
  s <- local_sync(settings = list())
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00", file = FALSE))
  s$run()
  judge <- function(outcome) {
    rules <- s$rules
    rules$versions$validation <- paste("invented rules", outcome)
    rules$validate <- function(...) {
      list(outcome = outcome, issues = data.frame(path = character(), code = character()))
    }
    revalidate_revisions(s$con, rules)
    sync_state(s)$outdated_interpretations
  }
  expect_equal(judge("quarantined"), 1)
  expect_equal(judge("valid"), 0)
})

test_that("N-05 a pause that Garmin asks for is kept, also if the lease is lost", {
  for (asleep in c(100, 200, 3600)) {
    s <- local_sync(settings = list())
    s$provider$answer <- function(request, number) {
      if (number == 2) {
        s$time$pass(asleep)
        respond("", 429L, `retry-after` = "7200")
      }
    }
    lost <- asleep > 180
    expect_equal(s$run()$reason, if (lost) "lease_lost" else "cooldown")
    # Nothing but the answer to this one request was noted.
    expect_equal(requests_table(s)$outcome, c("ok", "rate_limited"))
    expect_equal(sql(s, "SELECT state FROM sync_runs")$state, if (lost) "running" else "suspended")
    s$time$pass(7000)
    expect_equal(s$run()$reason, "cooldown", info = paste(asleep))
    expect_equal(s$provider$count(), 2)
    s$time$pass(201)
    expect_equal(s$run()$state, "finished")
    expect_sound_sync(s)
  }
})

test_that("Q-01 a group of old activities that are refused does not stop the others", {
  run <- function(s, ...) s$run(domains = c("activities", "recordings"), ...)
  for (operation in c("activity_detail", "activity_file")) {
    s <- local_sync()
    activities_every(s, 4, 30)
    # More than nine, one after the other.
    refused <- as.character(8:18)
    answer_with(s, operation, 403L, function(request) activity_of(request) %in% refused)
    days <- function(n) {
      for (i in seq_len(n)) {
        run(s)
        s$time$pass(DAY)
      }
    }
    read <- function() {
      sync_state(s)$activities[[if (operation == "activity_detail") "with_detail" else "with_file"]]
    }
    shown <- function() unlist(sync_state(s)$activities[c("details_refused", "files_refused")])
    days(6)
    expect_equal(read(), 19, info = operation)
    expect_false(any(shown()))
    asked <- activity_of(list(path = s$provider$paths(operation)))
    expect_true(all(table(asked[asked %in% refused]) == 1))
    # The same after the owner has tried again, and what is new is read too.
    run(s, retry = TRUE)
    s$provider$add(invented_activity(99, garmin_clock(s$time$wall + 3600)))
    s$time$pass(DAY)
    days(5)
    expect_equal(read(), 20, info = operation)
    expect_false(any(shown()))
    expect_sound_sync(s)
  }
})

test_that("Q-01 old activities that the owner has listed say nothing about the others", {
  s <- local_sync()
  activities_every(s, 4, 20, file = FALSE)
  s$run("incremental", domains = "activities")
  answer_with(s, "activity_detail", 403L, function(request) activity_of(request) %in% 8:18)
  for (some in list(8:10, 11:13, 14:16, 17:18)) {
    s$time$pass(DAY)
    s$run(domains = "activities", activities = as.character(some))
  }
  expect_equal(sync_state(s)$work$failed, 11)
  expect_false(sync_state(s)$activities$details_refused)
  s$time$pass(DAY)
  expect_true(is.na(s$run("incremental", domains = "activities")$reason))
})

test_that("Q-01 the newest activities alone do not decide either", {
  s <- local_sync()
  activities_every(s, 4, 30, file = FALSE)
  # Eleven in all, but there were answers between them.
  answer_with(s, "activity_detail", 403L, function(request) activity_of(request) %in% c(1:3, 10:17))
  for (i in 1:6) {
    s$run(domains = "activities")
    s$time$pass(DAY)
  }
  found <- sync_state(s)
  expect_equal(found$activities$with_detail, 19)
  expect_equal(found$work$failed, 11 * 2) # with their files
  expect_false(found$activities$details_refused)
})

test_that("S-02 one refused activity at the top does not decide for all", {
  s <- local_sync()
  activities_every(s, 4, 30, file = FALSE)
  answer_with(s, "activity_detail", 403L, function(request) activity_of(request) %in% c(1, 12:22))
  for (i in 1:8) {
    s$run(domains = "activities")
    s$time$pass(DAY)
  }
  found <- sync_state(s)$activities
  expect_equal(found$with_detail, 18)
  expect_false(found$details_refused)
})

test_that("Q-01 many refused years of history do not stop the latest days", {
  for (status in c(400L, 403L)) {
    s <- local_sync(settings = list(history_start = "2027-01-01"))
    answer_with(s, "hrv_daily", status, function(request) first_day(request) < "2030-02-01")
    s$run(domains = "hrv")
    for (i in 1:5) {
      s$time$pass(DAY / 5)
      s$run("backfill", domains = "hrv")
    }
    expect_gt(sync_state(s)$work$failed, 9)
    s$time$pass(DAY)
    expect_true(is.na(s$run("incremental", domains = "hrv")$reason), info = paste(status))
    hrv <- sync_state(s)$domains
    hrv <- hrv[hrv$operation == "hrv_daily", ]
    expect_equal(hrv$newest_day_read, local_day(s$time$clock))
    expect_false(hrv$refused)
    # Each part was asked for once.
    asked <- s$provider$paths("hrv_daily")
    old <- vapply(asked, function(path) first_day(list(path = path)), "") < "2030-02-01"
    expect_equal(anyDuplicated(asked[old]), 0)
  }
})

test_that("Q-01 one invalid request for the latest days adds nothing to the old ones", {
  s <- local_sync(settings = list(history_start = "2027-01-01"))
  answer_with(s, "hrv_daily", 400L, function(request) first_day(request) < "2030-02-01")
  s$run(domains = "hrv")
  for (i in 1:5) {
    s$time$pass(DAY / 5)
    s$run("backfill", domains = "hrv")
  }
  s$time$pass(DAY)
  answer_with(s, "hrv_daily", 400L)
  expect_equal(s$run("incremental", domains = "hrv")$reason, "recent_days_unread")
  s$provider$answer <- function(request, number) NULL
  s$time$pass(DAY)
  expect_true(is.na(s$run("incremental", domains = "hrv")$reason))
})

test_that("Q-01 the newest activities are those that there was an answer for", {
  s <- local_sync()
  activities_every(s, 3, 20)
  # Garmin has no file for the newest ones, which says nothing about the others.
  s$provider$answer <- function(request, number) {
    if (request$operation == "activity_file") {
      respond("", if (activity_of(request) %in% 1:3) 404L else 403L)
    }
  }
  for (i in 1:5) {
    s$run(domains = c("activities", "recordings"))
    s$time$pass(DAY)
  }
  expect_true(sync_state(s)$activities$files_refused)
  expect_equal(s$provider$count("activity_file"), 3 + 9)
})

test_that("Q-01 the latest days are asked for, also if the history was tried and refused before", {
  # No new day may begin in between.
  withr::local_envvar(TZ = "America/Los_Angeles")
  s <- local_sync(settings = list(history_start = "2027-01-01"))
  answer_with(s, "hrv_daily", 403L, function(request) first_day(request) < "2030-06-09")
  for (i in 1:5) {
    s$run("backfill", domains = "hrv")
    s$time$pass(3600)
  }
  expect_gt(sync_state(s)$work$failed, 9)
  expect_equal(nrow(sql(s, "SELECT 1 FROM sync_coverage WHERE completed_at IS NOT NULL")), 0)
  expect_true(is.na(s$run("incremental", domains = "hrv")$reason))
  expect_equal(coverage(s, "hrv_daily", "2030-06-15")$outcome, "complete")
})

test_that("Q-02 the latest days fit into one request, whatever the settings are", {
  highest <- lapply(SYNC_LIMITS[paste0("lookback_", WINDOW_OPERATIONS)], `[[`, 3)
  expect_true(all(unlist(highest) <= vapply(WINDOW_OPERATIONS, sync_window_days, 1)))
  s <- local_sync(settings = highest)
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
  expect_true(is.na(s$run()$reason))
  found <- sync_state(s)
  expect_equal(found$last_success_at, utc_text(s$time$wall))
  expect_equal(found$domains$days_complete, unname(unlist(highest)))
  expect_error(sync_settings(list(lookback_hrv_daily = 29)), "from 1 to 28",
               class = "superset_config_error")
})

test_that("Q-03 a kind for which every request is invalid is left alone too", {
  for (operation in c("activity_detail", "activity_file", "hrv_daily")) {
    s <- local_sync(settings = list(history_start = "2027-01-01"))
    if (operation != "hrv_daily") activities_every(s, 2, 30)
    answer_with(s, operation, 400L)
    domains <- if (operation == "hrv_daily") "hrv" else c("activities", "recordings")
    for (i in 1:5) {
      s$run(domains = domains)
      s$time$pass(DAY)
    }
    asked <- s$provider$count(operation)
    expect_true(asked %in% 9:12, info = paste(operation, asked))
    for (i in 1:3) {
      expect_equal(s$run(domains = domains)$reason, "provider_refused")
      s$time$pass(DAY)
    }
    expect_equal(s$provider$count(operation), asked)
  }
})

test_that("Q-07 the last success is that of the latest execution, also if a clock was ahead", {
  s <- local_sync(settings = list())
  s$time$wall <- s$time$wall + 20 * 3600
  s$run()
  s$time$wall <- s$time$wall - 20 * 3600
  s$time$pass(3600)
  expect_true(is.na(s$run()$reason))
  expect_equal(sync_state(s)$last_success_at, utc_text(s$time$wall))
})

test_that("O-7 showing the status does not ask the system about its start", {
  s <- local_sync()
  s$run()
  clock <- sync_clock(boot = stop("not needed"))
  shown <- sync_status(s$con, list(settings = sync_settings()), clock)
  expect_equal(shown$state, "finished")
  # Asked once, and then remembered.
  asked <- 0
  clock <- sync_clock(boot = {
    asked <- asked + 1
    "a start"
  })
  expect_equal(c(clock$boot(), clock$boot()), rep("a start", 2))
  expect_equal(asked, 1)
})
