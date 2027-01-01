# What the second and the later independent reviews of M2.5 found. See test-sync-review.R.

# ---- The second review ---------------------------------------------------------------------

test_that("N-01 details or files that are all refused are not asked for one by one", {
  # Not all kinds, because each execution takes time here.
  run <- function(s, ...) s$run(domains = c("activities", "recordings", "sleep"), ...)
  for (operation in c("activity_detail", "activity_file")) {
    s <- local_sync()
    activities_every(s, 2, 40)
    answer_with(s, operation, 403L)
    for (i in 1:8) {
      result <- run(s)
      s$time$pass(DAY)
    }
    # Three executions with three refusals each, and then no more.
    expect_equal(s$provider$count(operation), 9)
    expect_equal(result[1:2], list(state = "finished", reason = "provider_refused"))
    found <- sync_state(s)
    expect_equal(
      unlist(found$activities[c("details_refused", "files_refused")]),
      c(details_refused = operation == "activity_detail",
        files_refused = operation == "activity_file")
    )
    expect_false(any(found$domains$refused))
    # Other data is still read, and nothing piles up for what is refused.
    expect_equal(coverage(s, "sleep_daily", "2030-06-22")$outcome, "complete")
    waiting <- nrow(work_table(s, "state = 'pending'"))
    run(s)
    expect_equal(nrow(work_table(s, "state = 'pending'")), waiting)
    # Also after a year. The first review had looked at a few days only.
    s$time$pass(365 * DAY)
    run(s)
    expect_equal(s$provider$count(operation), 9)
    # The owner takes it up again. One answer is enough to go on with all others.
    s$provider$answer <- function(request, number) NULL
    run(s, retry = TRUE)
    for (i in 1:2) {
      s$time$pass(DAY)
      run(s)
    }
    found <- sync_state(s)$activities
    expect_false(found$details_refused || found$files_refused)
    expect_gt(s$provider$count(operation), 9 + 20)
    expect_sound_sync(s)
  }
})

test_that("N-01 an activity that was refused is not asked for again after some months", {
  run <- function(s) s$run(domains = c("activities", "recordings"))
  for (status in c(400L, 403L)) {
    for (operation in c("activity_detail", "activity_file")) {
      s <- local_sync(settings = list(history_start = "2030-06-01"))
      s$provider$add(invented_activity(1, "2030-06-14 10:00:00"),
                     invented_activity(2, "2030-06-13 10:00:00"))
      answer_with(s, operation, status, function(request) activity_of(request) == "1")
      asked <- function(id) sum(activity_of(list(path = s$provider$paths(operation))) == id)
      for (i in 1:5) {
        run(s)
        s$time$pass(100 * DAY)
      }
      expect_equal(asked("1"), 1, info = paste(status, operation))
      # The other one is, as before.
      expect_gt(asked("2"), 1)
      # A change at Garmin is a new reason to ask.
      s$provider$change("1", distance = 6000)
      s$time$pass(31 * DAY)
      for (i in 1:2) run(s)
      again <- asked("1")
      # Once, or for a file twice, because the list and the detail both say that it has changed.
      expect_true(again %in% 2:3, info = paste(status, operation, again))
      for (i in 1:3) {
        s$time$pass(100 * DAY)
        run(s)
      }
      expect_equal(asked("1"), again)
    }
  }
  # An activity without a file can get one later.
  s <- local_sync(settings = list(history_start = "2030-06-01"))
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00", file = FALSE))
  run(s)
  s$time$pass(181 * DAY)
  s$provider$change("1", file = TRUE)
  run(s)
  expect_equal(sync_state(s)$activities$with_file, 1)
})

test_that("N-01 access that is taken away later is noticed too, and nothing more is planned", {
  local_constant("RECONCILE_PER_RUN", c(windows = 5L, activity_detail = 4L, original_file = 4L))
  s <- local_sync()
  activities_every(s, 2, 25, file = FALSE)
  s$run()
  expect_equal(sync_state(s)$activities$with_detail, 25)
  answer_with(s, "activity_detail", 403L)
  s$time$pass(91 * DAY)
  for (i in 1:6) {
    s$run("reconciliation")
    s$time$pass(DAY)
  }
  # 25 answers of the past, and nine refusals since.
  expect_equal(s$provider$count("activity_detail"), 25 + 9)
  found <- sync_state(s)$activities
  expect_true(found$details_refused)
  # Three executions have planned four each. The other 13 are overdue, and it shows.
  expect_equal(nrow(work_table(s, "kind = 'detail' AND state IN ('pending', 'failed')")), 12)
  expect_equal(found$details_overdue, 13)
})

test_that("N-01 refusals with answers in between do not end the reading of a kind", {
  s <- local_sync()
  activities_every(s, 2, 40)
  answer_with(s, "activity_detail", 403L, function(request) {
    as.integer(activity_of(request)) %% 3 != 0
  })
  for (i in 1:6) {
    s$run()
    s$time$pass(DAY)
  }
  found <- sync_state(s)
  expect_equal(found$activities$with_detail, 13)
  expect_equal(found$work$failed, 27 * 2) # with their files
  expect_false(found$activities$details_refused)
  expect_equal(s$provider$count("activity_detail"), 40)
})
