# The second part of test-sync-review.R.

# ---- Rules that no test protected ------------------------------------------------------------

test_that("R-13 a window that is finished on a later day counts from the day it was begun", {
  s <- local_sync(settings = list(run_requests = 2))
  for (i in 1:25) {
    s$provider$add(invented_activity(i, garmin_clock(SYNC_NOW - 13 * DAY + i * 12 * 3600),
                                     file = FALSE))
  }
  s$run("incremental", domains = "activities")
  expect_equal(coverage(s, "activity_list", "2030-06-15")$outcome, "partial")
  # The execution of the next day reads newer days first, and may stop before this window. So the
  # same window goes on here.
  s$time$pass(24 * 3600)
  s$own(settings = list(), function(sync) {
    sync$left_over <- 0
    do_work(sync, as.list(
      db_query(sync$con, "SELECT * FROM sync_work WHERE kind = 'window'")
    ))
  })
  found <- coverage(s, "activity_list", "2030-06-15")
  # After midnight. What happened on the first day after the first page was not seen.
  expect_equal(substr(found$completed_at, 1, 10), "2030-06-16")
  expect_equal(found$completed_on, "2030-06-15")
})

test_that("R-13 absence is only noted if the answer leaves no doubt", {
  start <- function(env = parent.frame()) {
    s <- local_sync(env, settings = list(history_start = "2030-04-01"))
    s$provider$add(invented_activity(1, "2030-04-20 10:00:00"),
                   invented_activity(2, "2030-04-21 10:00:00"))
    for (i in 1:2) s$run()
    s
  }
  later <- function(s) {
    for (i in 1:3) {
      s$time$pass(31 * DAY)
      s$run()
    }
    sql(s, "SELECT r.identity_key AS key FROM sync_absence_checks JOIN raw_records r
              USING (raw_record_id)")$key
  }
  # An entry without an identifier could be the missing one.
  s <- start()
  s$provider$answer <- function(request, number) {
    if (request$operation == "activity_list") {
      answer <- s$provider$ordinary(request)
      answer$body <- charToRaw(sub('"activityId": ?1,', '"activityId":null,',
                                   rawToChar(answer$body)))
      answer
    }
  }
  expect_equal(later(s), character())
  # What the owner has deleted here is not looked for. The other one is.
  t <- start()
  suppress(t, "activity", "id:1")
  t$provider$activities <- list()
  expect_equal(unique(later(t)), "id:2")
  expect_equal(sync_state(t)$absent_records, 1)
})

test_that("R-13 the detail of another activity is not saved", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00", file = FALSE),
                 invented_activity(2, "2030-06-13 10:00:00", file = FALSE))
  s$provider$answer <- function(request, number) {
    if (request$operation == "activity_detail") {
      s$provider$ordinary(utils::modifyList(request, list(path = sub("/1$", "/2", request$path))))
    }
  }
  s$run()
  found <- work_table(s, "kind = 'detail'")
  expect_equal(found$state[found$key == "id:1"], "review")
  saved <- sql(s, "SELECT identity_key FROM raw_records WHERE operation = 'activity_detail'")
  expect_equal(saved$identity_key, "id:2")
})

test_that("R-13 a page with more than was asked for, or with nothing at all, is no answer", {
  s <- local_sync(settings = list(history_start = "2030-06-01"))
  for (i in 1:45) {
    s$provider$add(invented_activity(i, garmin_clock(SYNC_NOW - i * 6 * 3600), file = FALSE))
  }
  s$provider$answer <- function(request, number) {
    if (request$operation == "activity_list") {
      request$query$limit <- 1000
      s$provider$ordinary(request)
    }
  }
  s$run("incremental", domains = "activities")
  expect_equal(count_rows(s, "raw_records"), 0)
  expect_equal(coverage(s, "activity_list", "2030-06-14")$outcome, "failed")

  t <- local_sync()
  t$provider$add(invented_activity(1, "2030-06-14 10:00:00", file = FALSE))
  answer_with(t, "activity_detail", 204L)
  t$run()
  found <- work_table(t, "kind = 'detail'")
  expect_false(found$state == "completed")
  expect_equal(found$reason, "invalid_response")
})

test_that("R-13 a window whose answer is too large is divided until it fits", {
  s <- local_sync(settings = list(history_start = "2030-05-01"))
  s$provider$days$sleep_daily <- c("2030-05-05", "2030-06-14")
  s$provider$answer <- function(request, number) {
    if (request$operation == "sleep_daily" && diff(as.Date(days_of(request))) >= 3) {
      garmin_abort("response_too_large", "sleep_daily")
    }
  }
  for (i in 1:3) {
    s$run(domains = "sleep")
    s$time$pass(3600)
  }
  found <- sync_state(s)$domains
  expect_equal(found$days_complete[found$operation == "sleep_daily"], 46)
  expect_gt(nrow(work_table(s, "state = 'cancelled' AND reason = 'divided'")), 2)
  expect_equal(sync_state(s)$work$failed, 0)
  expect_equal(count_rows(s, "raw_records"), 2)
  expect_sound_sync(s)
})

test_that("R-13 a recording that the changed activity puts in doubt is checked and withheld", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 12:00:00", elapsed = 3600, file_elapsed = 3600))
  s$run()
  expect_equal(recording_state(s)[c("outcome", "outdated")],
               data.frame(outcome = "partially_verified", outdated = 0L))
  samples <- count_rows(s, "core_activity_samples")
  # Between the accepted difference and a contradiction.
  s$provider$change("1", elapsed = 3700)
  s$time$pass(DAY)
  s$run()
  found <- recording_state(s)
  expect_equal(found$outcome, "review_required")
  # The earlier recording is kept, and it says that it is out of date (E4).
  expect_equal(c(found$outdated, sync_state(s)$recordings$outdated), c(1, 1))
  expect_equal(count_rows(s, "core_activity_samples"), samples)
})

test_that("R-13 a recording is checked again if only the sport of the activity changes", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 12:00:00", sport = 1))
  s$run()
  expect_equal(recording_state(s)$outcome, "verified")
  # Time and distance are the same, so the file itself would not be read again because of this.
  s$provider$change("1", type = "cycling")
  s$time$pass(DAY)
  s$run()
  expect_equal(recording_state(s)$outcome, "conflict")
})

test_that("R-13 a changed clock does not end an execution that still owns everything", {
  for (jump in c(3600, -3600, 40 * DAY)) {
    s <- local_sync(settings = list(history_start = "2030-06-01"))
    s$provider$answer <- function(request, number) {
      if (number == 3) s$time$wall <- s$time$wall + jump
      NULL
    }
    expect_equal(s$run()$state, "finished", info = paste(jump))
    expect_gt(s$provider$count(), 5)
  }
})

test_that("R-13 a request to stop is seen by the gate and during a wait", {
  s <- local_sync()
  ask <- function() run_sql(s, "UPDATE sync_runs SET cancel_requested = 1")
  s$own(function(sync) {
    # Nothing to wait for before the first request.
    request <- requester(sync, s$provider)
    ask()
    expect_equal(request(), "owner_request")
    expect_equal(s$provider$count(), 0)
  })
  s$own(function(sync) {
    sleep <- sync$clock$sleep
    sync$clock$sleep <- function(seconds) {
      if (length(s$time$waits) == 2) ask()
      sleep(seconds)
    }
    stopped <- tryCatch(pause(sync, 300), sync_stop = function(e) e$reason)
    expect_equal(stopped, "owner_request")
    expect_equal(s$time$waits, rep(10, 3))
  })
})

test_that("R-13 a request belongs to an item that is being done and whose parent is done", {
  s <- local_sync()
  s$own(function(sync) {
    request <- requester(sync, s$provider)
    id <- sync$work$work_id
    db_execute(sync$con, "UPDATE sync_work SET state = 'pending' WHERE work_id = ?", id)
    expect_equal(request(), "work_not_ready")
    child <- ingest_transaction(sync$con, function() {
      add_window(sync, "weight", c("2030-06-01", "2030-06-02"), "incremental")
    })
    db_execute(sync$con, "UPDATE sync_work SET state = 'running', depends_on = ? WHERE work_id = ?",
               id, child)
    sync$work$work_id <- child
    expect_equal(request(), "work_not_ready")
    db_execute(sync$con, "UPDATE sync_work SET state = 'completed' WHERE work_id = ?", id)
    expect_equal(request(), "sent")
    db_execute(sync$con, "UPDATE sync_work SET state = 'pending' WHERE work_id = ?", child)
  })
  expect_equal(s$provider$count(), 1)
})

test_that("R-13 a request that a limit still counts is not removed from the log", {
  s <- local_sync(settings = list(run_requests = 2, hour_requests = 2))
  s$own(function(sync) requester(sync, s$provider)())
  # The clock is set forward by more than the log is kept. In truth a minute has passed.
  s$time$wall <- s$time$wall + 40 * DAY
  s$time$pass(60)
  s$own(function(sync) {
    recover(sync)
    expect_equal(nrow(requests_table(s)), 1)
    expect_equal(request_capacity(sync)$json, 1)
  })
})

test_that("R-13 days are overdue as long as they were not read again", {
  s <- local_sync(settings = list(history_start = "2030-05-01"))
  s$run()
  s$time$pass(40 * DAY)
  overdue <- function() {
    found <- sync_state(s)$domains
    found$days_overdue[found$operation == "weight"]
  }
  before <- overdue()
  expect_gt(before, 20)
  # The check fails. An item for these days exists, but they are as overdue as before.
  answer_with(s, "weight", 400L, function(request) first_day(request) < "2030-07-01")
  s$run(domains = "body")
  expect_gt(nrow(work_table(s, "operation = 'weight' AND state = 'failed'")), 0)
  expect_equal(overdue(), before)
})

test_that("R-13 days are the days of the owner's time zone, also when clocks and years change", {
  # The original one comes back at the end.
  withr::local_envvar(TZ = "UTC")
  for (zone in c("America/Los_Angeles", "Pacific/Kiritimati", "Europe/Zurich")) {
    # Around the end of a year, a leap day, and both changes of the clock.
    for (start in c("2031-12-30 23:30:00", "2032-02-27 10:30:00", "2032-03-13 09:59:50",
                    "2032-10-30 23:58:00")) {
      Sys.setenv(TZ = zone)
      now <- as.numeric(as.POSIXct(start, tz = "UTC"))
      s <- local_sync(settings = list(history_start = format(as.Date(start) - 40)), now = now)
      s$provider$days$daily_summary <- format(as.Date(start) + (-50:10))
      for (i in 1:5) {
        s$run(domains = "daily")
        if (i < 5) s$time$pass(DAY * 0.97)
      }
      today <- format(as.POSIXct(s$time$wall, origin = "1970-01-01"), "%Y-%m-%d", tz = zone)
      expected <- format(seq(as.Date(start) - 40, as.Date(today), by = 1))
      found <- sql(s, "SELECT local_date, records, completed_on FROM sync_coverage
                       WHERE completed_at IS NOT NULL ORDER BY 1")
      expect_equal(found$local_date, expected, info = paste(zone, start))
      expect_true(all(found$records == 1))
      # A day is only settled if it was read after it had ended.
      expect_true(all(found$completed_on[found$local_date < today] >
                        found$local_date[found$local_date < today]))
      expect_equal(sql(s, "SELECT substr(identity_key, 6) AS d FROM raw_records ORDER BY 1")$d,
                   expected)
    }
  }
})
