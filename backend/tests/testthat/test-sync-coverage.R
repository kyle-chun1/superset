# Gate 5: what is read first, which days count as read, and how the requests are shared.

windows_of <- function(s, operation) {
  unique(s$provider$log[s$provider$log$operation == operation, c("from", "to")])
}
length_of <- function(windows) as.integer(as.Date(windows$to) - as.Date(windows$from)) + 1L

test_that("G5.1, G5.4 and G5.5 history is read from new to old, in windows that Garmin allows", {
  s <- local_sync(settings = list(history_start = "2029-01-10"))
  s$provider$latency <- 0
  s$provider$add(invented_activity(1, "2029-01-09 12:00:00"))
  expect_equal(run_to_end(s)$state, "finished")
  for (operation in c("activity_list", "daily_summary", "sleep_daily")) {
    windows <- windows_of(s, operation)
    history <- windows[windows$to != "2030-06-15", ]
    expect_equal(nrow(windows) - nrow(history), 1, info = operation)
    expect_false(is.unsorted(rev(as.Date(history$to))), info = operation)
    # To the day that the owner has set, not before it, and without a gap or an overlap.
    expect_equal(min(windows$from), "2029-01-10", info = operation)
    expect_equal(
      sum(length_of(windows)), as.integer(as.Date("2030-06-15") - as.Date("2029-01-10")) + 1
    )
    expect_lte(max(length_of(windows)), sync_window_days(operation))
  }
  expect_equal(max(length_of(windows_of(s, "daily_summary"))), 365)
  expect_equal(max(length_of(windows_of(s, "sleep_daily"))), 31)
  # These two have their dates in the path.
  days <- sql(s, "SELECT operation, count(*) AS n, min(local_date) AS first FROM sync_coverage
    WHERE completed_at IS NOT NULL GROUP BY 1")
  expect_equal(unique(days$n), 522)
  expect_equal(unique(days$first), "2029-01-10")
  longest <- sql(s, "SELECT operation, max(julianday(window_end) - julianday(window_start) + 1) AS n
    FROM sync_work WHERE kind = 'window' GROUP BY 1 ORDER BY 1")
  expect_equal(longest$n, c(90, 365, 28, 31, 364))
  expect_equal(count_rows(s, "core_activities"), 0)
  expect_equal(sync_state(s)$backfill$state, "complete")
})

test_that("G5.2 lists come before activities, and details before files", {
  s <- local_sync()
  s$provider$add(
    invented_activity(1, "2030-06-14 12:00:00"), invented_activity(2, "2030-03-14 12:00:00")
  )
  s$run()
  order_of <- function(path) match(TRUE, endsWith(s$provider$log$path, path))
  for (id in c("1", "2")) {
    detail <- order_of(paste0("activity/", id))
    file <- max(which(s$provider$log$operation == "activity_file" &
                        endsWith(s$provider$log$path, paste0("/", id))))
    expect_lt(detail, file)
  }
  # The files of the recent days do not wait for the whole history.
  expect_match(s$provider$paths("activity_file")[1], "/1$")
})

test_that("G5.3 many empty windows do not end the search", {
  s <- local_sync(settings = list(history_start = "2020-01-01"))
  s$provider$latency <- 0
  s$provider$add(invented_activity(1, "2020-01-01 12:00:00"))
  s$run("backfill", domains = "activities")
  expect_gt(nrow(windows_of(s, "activity_list")), 40)
  expect_equal(count_rows(s, "core_activities"), 1)
  empty <- coverage(s, "activity_list", "2025-05-05")
  expect_equal(empty[c("outcome", "records")], list(outcome = "complete", records = 0L))
})

test_that("without an earliest day no history is read, and the status says so", {
  s <- local_sync(settings = list())
  s$run()
  expect_equal(min(sql(s, "SELECT local_date FROM sync_coverage")[[1]]), "2030-06-02")
  expect_equal(sync_state(s)$backfill$state, "not_configured")
})

test_that("G5.6, G5.7 and G5.11 a part of the pages is not a complete window", {
  s <- local_sync()
  crowded_day(s, "2030-06-10", 1:45)
  s$provider$answer <- function(request, number) {
    if (request$operation == "activity_list" && request$query$start == 40) respond("", 503L)
  }
  s$run("incremental", domains = "activities")
  day <- coverage(s, "activity_list", "2030-06-10")
  expect_equal(day[c("outcome", "reason", "completed_at", "records")],
               list(outcome = "partial", reason = "provider_unavailable",
                    completed_at = NA_character_, records = NA_integer_))
  found <- as.list(sync_state(s)$domains[1, ])
  expect_equal(c(found$days_complete, found$days_partial), c(0, 14))
  expect_true(is.na(found$newest_day_read))
  expect_true(is.na(sync_state(s)$last_success_at))
  expect_equal(count_rows(s, "core_activities"), 40)
  # The next execution goes on where the pages ended.
  s$provider$answer <- function(request, number) NULL
  s$time$pass(3600)
  before <- s$provider$count()
  result <- s$run("incremental", domains = "activities")
  later <- s$provider$log[-seq_len(before), ]
  expect_equal(as.integer(later$offset[later$operation == "activity_list"]), c(40, 45))
  # Now all of the latest days were read. It is no "last success", because sleep was not asked for.
  expect_true(is.na(result$reason))
  day <- coverage(s, "activity_list", "2030-06-10")
  expect_equal(day[c("outcome", "records")], list(outcome = "complete", records = 45L))
  expect_equal(count_rows(s, "core_activities"), 45)
  expect_sound_sync(s)
})

test_that("G5.8 a window with too many records is divided until it can be read", {
  local_constant("SYNC_WINDOW_RECORDS", 40L)
  s <- local_sync()
  for (day in 1:5) crowded_day(s, sprintf("2030-06-0%d", day + 2), day * 100 + 1:15)
  run_to_end(s, "incremental", domains = "activities")
  expect_equal(count_rows(s, "core_activities"), 75)
  days <- sql(s, "SELECT outcome, completed_at IS NOT NULL AS done, records FROM sync_coverage
    WHERE operation = 'activity_list' ORDER BY local_date")
  expect_equal(days$outcome, rep("complete", 14))
  expect_equal(days$records, c(0, rep(15, 5), rep(0, 8)))
  found <- work_table(s, "kind = 'window'")
  expect_true("divided" %in% found$reason)
  expect_setequal(found$state, c("completed", "cancelled"))
  expect_sound_sync(s)
})

test_that("G5.9 a single day that is too much stays incomplete, and the others do not", {
  local_constant("SYNC_WINDOW_RECORDS", 20L)
  s <- local_sync(settings = list(history_start = "2030-05-20"))
  crowded_day(s, "2030-06-10", 1:25)
  crowded_day(s, "2030-05-25", 101:125)
  run_to_end(s)
  for (day in c("2030-06-10", "2030-05-25")) {
    found <- coverage(s, "activity_list", day)
    expect_equal(found[c("outcome", "reason", "completed_at")],
                 list(outcome = "partial", reason = "page_limit", completed_at = NA_character_))
  }
  status <- sync_state(s)
  expect_equal(status$domains$days_partial[1], 2)
  expect_equal(status$domains$days_complete[1], 27 - 2)
  expect_equal(status$work$review, 2)
  expect_equal(status$backfill$state, "incomplete")
  # It does not try the same again and again.
  before <- s$provider$count("activity_list")
  s$time$pass(DAY)
  s$run()
  expect_lte(s$provider$count("activity_list") - before, 12)
  expect_equal(coverage(s, "activity_list", "2030-05-25")$outcome, "partial")
  expect_sound_sync(s)
})

test_that("a list that repeats itself does not turn in circles", {
  s <- local_sync()
  crowded_day(s, "2030-06-10", 1:20)
  s$provider$answer <- function(request, number) {
    if (request$operation == "activity_list" && request$query$start > 0) {
      request$query$start <- 0
      s$provider$ordinary(request)
    }
  }
  s$run("incremental", domains = "activities")
  expect_equal(count_rows(s, "core_activities"), 20)
  expect_equal(coverage(s, "activity_list", "2030-06-10")$reason, "no_progress")
  expect_equal(coverage(s, "activity_list", "2030-06-15")$outcome, "complete")
  expect_lt(s$provider$count("activity_list"), 30)
})

test_that("G5.10 windows that overlap leave one state for each day", {
  s <- local_sync()
  s$provider$days$daily_summary <- c("2030-06-10", "2030-06-15")
  s$run(domains = "daily")
  s$time$pass(3 * DAY)
  s$run(domains = "daily")
  expect_equal(
    sql(s, "SELECT count(*) AS n, count(DISTINCT local_date) AS days, sum(records) AS records
      FROM sync_coverage"),
    data.frame(n = 169L, days = 169L, records = 2L)
  )
  # A failure later does not take back what was read, and says what happened.
  s$provider$answer <- function(request, number) {
    if (request$operation == "daily_summary") respond("", 404L)
  }
  done <- coverage(s, "daily_summary", "2030-06-15")
  s$time$pass(DAY)
  s$run("incremental", domains = "daily")
  now <- coverage(s, "daily_summary", "2030-06-15")
  expect_equal(now[c("completed_at", "records")], done[c("completed_at", "records")])
  expect_equal(now[c("outcome", "reason")], list(outcome = "failed", reason = "not_found"))
  # The day that was never read is not hidden behind that.
  expect_equal(sync_state(s)$domains$days_failed[2], 1)
})

test_that("a day that was not over yet is read again after the pause", {
  s <- local_sync()
  s$run()
  s$time$pass(40 * DAY)
  # First only recent days, so there is a gap.
  s$run("incremental")
  last <- utils::tail(windows_of(s, "sleep_daily"), 1)
  expect_equal(c(last$from, last$to), c("2030-06-25", "2030-07-25"))
  s$run("backfill")
  gaps <- sql(s, "SELECT operation, count(*) AS n FROM sync_coverage
    WHERE completed_on > local_date OR local_date = '2030-07-25' GROUP BY 1")
  expect_equal(unique(gaps$n), 206)
})

test_that("G5.12 each kind of data has its own progress", {
  s <- local_sync()
  s$provider$answer <- function(request, number) {
    if (request$operation == "hrv_daily") respond("", 404L)
  }
  s$run()
  found <- sync_state(s)$domains
  expect_equal(found$days_complete, c(166, 166, 166, 0, 166))
  expect_equal(found$newest_day_read[c(1, 4)], c("2030-06-15", NA))
  expect_gt(found$days_failed[4], 0)
})

# Many items of each workload that need nothing but a request.
fill_queue <- function(sync, workloads, each) {
  ingest_transaction(sync$con, function() {
    for (workload in workloads) {
      for (i in seq_len(each)) {
        key <- sprintf("id:%d%04d", match(workload, names(SYNC_SHARES$during)), i)
        add_activity(sync, "activity_detail", key, workload, "2030-06-01")
      }
    }
  })
}
# What the scheduler chooses, one after the other, as if each took one request.
choose <- function(sync, n) {
  vapply(seq_len(n), function(i) {
    work <- next_provider(sync)
    ingest_transaction(sync$con, function() {
      start_work(sync, work)
      finish_work(sync, work$work_id, "completed")
      db_execute(
        sync$con, "INSERT INTO sync_requests
            (run_id, work_id, category, operation, workload, dispatched_at, counted_at, outcome)
          VALUES (?, ?, 'json', 'activity_detail', ?, ?, ?, 'ok')",
        sync$run_id, work$work_id, work$workload, utc_text(s_now(sync)), s_now(sync)
      )
    })
    work$workload
  }, "")
}
s_now <- function(sync) sync$clock$now()
shares_of <- function(chosen) {
  table(factor(chosen, c("incremental", "backfill", "reconciliation"))) |> as.integer()
}

test_that("G5.13 to G5.17 and G5.20 the shares hold, also over many small executions", {
  s <- local_sync()
  first <- character()
  for (i in 1:2) {
    s$own(function(sync) {
      sync$left_over <- 0
      if (i == 1) fill_queue(sync, c("incremental", "backfill", "reconciliation"), 100)
      first <<- c(first, choose(sync, 50)) # nolint: assignment_linter.
    })
    s$time$pass(2 * 3600)
  }
  expect_equal(first[1], "incremental")
  expect_equal(shares_of(first), c(70, 20, 10))
  # Nobody waits long: in every 10 requests there is history, and in every 20 a check.
  expect_lte(max(diff(which(first == "backfill"))), 10)
  expect_lte(max(diff(which(first == "reconciliation"))), 20)

  # The same with 25 executions of 4 requests each.
  t <- local_sync()
  chosen <- character()
  for (i in 1:25) {
    t$own(function(sync) {
      sync$left_over <- 0
      if (i == 1) fill_queue(sync, c("incremental", "backfill", "reconciliation"), 100)
      chosen <<- c(chosen, choose(sync, 4)) # nolint: assignment_linter.
    })
    t$time$pass(600)
  }
  expect_equal(shares_of(chosen), c(70, 20, 10))

  # Without history the shares change, and an unused share is not wasted.
  u <- local_sync()
  for (i in 1:2) {
    u$own(function(sync) {
      sync$left_over <- 0
      if (i == 1) fill_queue(sync, c("incremental", "reconciliation"), 100)
      expect_equal(shares_of(choose(sync, 30)), c(21, 0, 9))
      expect_equal(shares_of(choose(sync, 20)), c(14, 0, 6))
    })
    u$time$pass(2 * 3600)
  }
  v <- local_sync()
  v$own(function(sync) {
    sync$left_over <- 0
    fill_queue(sync, "reconciliation", 30)
    expect_equal(shares_of(choose(sync, 30)), c(0, 0, 30))
  })
})

test_that("G5.14 and G5.15 history and checks advance with the smallest budgets", {
  # Two executions a day, each with a token and one single read.
  s <- local_sync(
    settings = list(history_start = "2030-05-01", run_requests = 2, reconcile_sleep_daily = 7)
  )
  s$provider$latency <- 0
  s$provider$add(invented_activity(1, "2030-06-14 12:00:00"))
  done <- NULL
  for (i in 1:60) {
    s$run()
    s$time$pass(DAY / 2)
    done <- c(done, sync_state(s)$backfill$days_done)
  }
  expect_gt(done[60], done[20])
  expect_equal(recording_state(s)$outcome, "partially_verified")
  read <- sql(
    s, "SELECT operation, count(*) AS n FROM sync_requests WHERE category <> 'token' GROUP BY 1"
  )
  expect_setequal(read$operation, c("activity_list", "daily_summary", "sleep_daily", "hrv_daily",
                                    "weight", "activity_detail", "activity_file"))
  used <- sql(s, "SELECT DISTINCT workload FROM sync_requests WHERE category <> 'token'")$workload
  expect_setequal(used, c("incremental", "backfill", "reconciliation"))
  expect_accounted(s)
  expect_sound_sync(s)
})

test_that("G5.18 a limit is stronger than any share", {
  s <- local_sync(
    settings = list(history_start = "2030-05-01", hour_requests = 2, run_requests = 2)
  )
  s$own(function(sync) {
    sync$left_over <- 0
    fill_queue(sync, c("incremental", "backfill"), 5)
    choose(sync, 2)
    expect_error(next_provider(sync), class = "sync_stop")
  })
})
