# Gate 6: what is read again and when, what follows from a change, and what a missing record means.

revisions_of <- function(s, operation) {
  sql(s, "SELECT v.revision_number AS n,
      json_extract(v.payload, '$.heartRate.restingValue') AS value
    FROM raw_record_revisions v JOIN raw_records r USING (raw_record_id)
    WHERE r.operation = '%s' ORDER BY v.raw_revision_id", operation)
}
rate <- function(s) sql(s, "SELECT resting_hr_bpm FROM core_daily_health")[[1]]

test_that("G6.1 and G6.2 each kind of data has its own lookback", {
  first <- function(s) {
    found <- sql(s, "SELECT operation, julianday(window_end) - julianday(window_start) + 1 AS n
      FROM sync_work WHERE kind = 'window'")
    stats::setNames(found$n, found$operation)[WINDOW_OPERATIONS]
  }
  s <- local_sync()
  s$run("incremental")
  expect_equal(unname(first(s)), c(14, 7, 7, 7, 14))
  t <- local_sync(settings = list(lookback_sleep_daily = 20, lookback_weight = 3))
  t$run("incremental")
  expect_equal(unname(first(t)), c(14, 7, 20, 7, 3))
})

test_that("G6.3 a late record inside the lookback is found, one outside waits for the check", {
  s <- local_sync()
  s$run()
  s$provider$days$sleep_daily <- "2030-06-10"
  s$provider$days$daily_summary <- "2030-05-01"
  s$time$pass(DAY)
  s$run()
  expect_equal(count_rows(s, "core_sleep_sessions"), 1)
  expect_equal(count_rows(s, "core_daily_health"), 0)
  expect_equal(coverage(s, "sleep_daily", "2030-06-10")$records, 1)
  # G6.4 and G6.9: exactly when the 30 days are over.
  s$time$pass(28 * DAY)
  s$run()
  expect_equal(count_rows(s, "core_daily_health"), 0)
  s$time$pass(DAY + 60)
  expect_gt(sync_state(s)$domains$days_overdue[2], 0) # G6.10
  s$run()
  expect_equal(count_rows(s, "core_daily_health"), 1)
  # Sleep has more windows than one execution takes up again.
  expect_equal(sync_state(s)$domains$days_overdue[c(1, 2, 5)], c(0, 0, 0))
  expect_sound_sync(s)
})

test_that("G6.5 and G6.6 a new activity gets its detail and file, and a new name no file", {
  s <- local_sync()
  s$provider$add(
    invented_activity(1, "2030-06-14 12:00:00"), invented_activity(2, "2030-06-13 12:00:00")
  )
  s$run()
  expect_equal(c(s$provider$count("activity_detail"), s$provider$count("activity_file")), c(2, 2))
  s$provider$change("1", name = "ANOTHER INVENTED NAME")
  s$time$pass(DAY)
  s$run()
  # Only for the one that has changed, and without its file.
  expect_match(s$provider$paths("activity_detail")[3], "/1$")
  expect_equal(c(s$provider$count("activity_detail"), s$provider$count("activity_file")), c(3, 2))
  # G6.7: another duration can mean another recording.
  s$provider$change("1", elapsed = 5)
  s$time$pass(DAY)
  s$run()
  expect_equal(c(s$provider$count("activity_detail"), s$provider$count("activity_file")), c(4, 3))
  expect_equal(sql(s, "SELECT elapsed_duration_s AS s FROM core_activities ORDER BY s")$s, c(4, 5))
  expect_equal(recording_state(s)$outcome, rep("partially_verified", 2))
  # Nothing changes, so nothing follows.
  s$time$pass(DAY)
  s$run()
  expect_equal(c(s$provider$count("activity_detail"), s$provider$count("activity_file")), c(4, 3))
  expect_sound_sync(s)
})

test_that("an activity that was entered by hand has no file to ask for", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 12:00:00", manual = TRUE))
  s$run()
  expect_equal(work_table(s, "kind = 'recording'")$reason, "entered_by_hand")
  s$time$pass(200 * DAY)
  s$run()
  expect_equal(s$provider$count("activity_file"), 0)
})

test_that("G6.8 what has failed is read later without any other change", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 12:00:00"))
  s$provider$answer <- function(request, number) {
    if (request$operation %in% c("activity_file", "sleep_daily")) respond("", 503L)
  }
  s$run("incremental")
  expect_true(is.na(sync_state(s)$last_success_at))
  s$provider$answer <- function(request, number) NULL
  # Not before the wait of 15 minutes is over.
  before <- s$provider$count("activity_file")
  s$time$pass(300)
  s$run("incremental")
  expect_equal(s$provider$count("activity_file"), before)
  s$time$pass(900)
  s$run("incremental")
  expect_equal(recording_state(s)$outcome, "partially_verified")
  expect_equal(coverage(s, "sleep_daily", "2030-06-14")$outcome, "complete")
  expect_equal(sync_state(s)$last_success_at, sync_state(s)$last_run$finished_at)
  expect_sound_sync(s)
})

test_that("G6.9 details are read again after 90 days and files after 180", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 12:00:00"))
  s$run()
  counts <- function() c(s$provider$count("activity_detail"), s$provider$count("activity_file"))
  versions <- count_rows(s, "core_observation_versions")
  s$time$pass(89 * DAY)
  s$run()
  expect_equal(counts(), c(1, 1))
  s$time$pass(DAY + 60)
  expect_equal(sync_state(s)$activities$details_overdue, 1)
  s$run()
  expect_equal(counts(), c(2, 1))
  s$time$pass(89 * DAY)
  s$run()
  expect_equal(counts(), c(2, 1))
  s$time$pass(DAY + 60)
  expect_equal(sync_state(s)$activities$files_overdue, 1)
  s$run()
  expect_equal(counts(), c(3, 2))
  # The same answers give no revision, no new file and no work for the canonical layer.
  expect_equal(count_rows(s, "raw_record_revisions"), 3)
  expect_equal(count_rows(s, "core_observation_versions"), versions)
  expect_equal(count_rows(s, "raw_sample_blocks"), 3)
  expect_sound_sync(s)
})

test_that("checks that fall due together are spread over several executions", {
  s <- local_sync()
  for (id in 1:28) {
    s$provider$add(invented_activity(id, sprintf("2030-05-%02d 12:00:00", id), file = FALSE))
  }
  s$run()
  s$time$pass(DAY)
  s$run()
  before <- s$provider$count("activity_detail")
  expect_equal(before, 28)
  s$time$pass(95 * DAY)
  # Only the activities, so that the limit of requests is not what spreads them.
  s$run("reconciliation", domains = "activities")
  expect_equal(s$provider$count("activity_detail") - before, RECONCILE_PER_RUN[["activity_detail"]])
  expect_equal(
    sync_state(s)$activities$details_overdue, 28 - RECONCILE_PER_RUN[["activity_detail"]]
  )
  s$time$pass(DAY)
  s$run()
  expect_equal(sync_state(s)$activities$details_overdue, 0)
})

test_that("G6.11 to G6.14 A, A, B, A keeps every occurrence, and the last one is in use", {
  s <- local_sync()
  s$provider$days$daily_summary <- "2030-06-14"
  for (value in c(60, 60, 70, 60)) {
    s$provider$value <- value
    s$run("incremental")
    expect_equal(rate(s), value)
    s$time$pass(3600)
  }
  expect_equal(revisions_of(s, "daily_summary"), data.frame(n = 1:3, value = c(60, 70, 60)))
  expect_sound_sync(s)
})

test_that("G6.15 to G6.17 a failed interpretation keeps the last good one and is seen", {
  s <- local_sync()
  s$provider$days$daily_summary <- "2030-06-14"
  s$provider$days$sleep_daily <- "2030-06-14"
  s$run()
  sleep <- sql(s, "SELECT * FROM core_sleep_sessions")
  versions <- count_rows(s, "core_observation_versions")

  s$provider$value <- 70
  # The database refuses the new values.
  run_sql(s, "CREATE TRIGGER broken BEFORE UPDATE ON core_daily_health
    BEGIN SELECT RAISE(ABORT, 'PRIVATE-MARKER'); END")
  run_sql(s, "CREATE TRIGGER broken_too BEFORE DELETE ON core_daily_health
    BEGIN SELECT RAISE(ABORT, 'PRIVATE-MARKER'); END")
  s$time$pass(DAY)
  s$run()
  expect_equal(rate(s), 60)
  expect_equal(revisions_of(s, "daily_summary")$value, c(60, 70))
  expect_equal(sync_state(s)$outdated_interpretations, 1)
  expect_true(is.na(match("PRIVATE-MARKER", unlist(work_table(s)))))

  # The repair needs no request.
  run_sql(s, "DROP TRIGGER broken")
  run_sql(s, "DROP TRIGGER broken_too")
  s$time$pass(DAY)
  before <- s$provider$count()
  s$run("local")
  expect_equal(s$provider$count(), before)
  expect_equal(rate(s), 70)
  expect_equal(sync_state(s)$outdated_interpretations, 0)
  # Nothing else was calculated again.
  expect_equal(sql(s, "SELECT * FROM core_sleep_sessions"), sleep)
  expect_equal(count_rows(s, "core_observation_versions"), versions + 1)
  expect_sound_sync(s)
})

test_that("G6.18 what the owner has deleted does not come back", {
  s <- local_sync()
  s$provider$add(
    invented_activity(1, "2030-06-14 12:00:00"), invented_activity(2, "2030-06-13 12:00:00")
  )
  suppress(s, "activity", "id:1", 1)
  s$run()
  s$time$pass(100 * DAY)
  s$run()
  expect_equal(sql(s, "SELECT DISTINCT identity_key AS k FROM raw_records")$k, "id:2")
  expect_false(any(endsWith(s$provider$log$path, "/1")))
  expect_equal(count_rows(s, "core_activities"), 1)
})

# Reading the past again, once after each interval.
check_again <- function(s, times = 1) {
  for (i in seq_len(times)) {
    s$time$pass(31 * DAY)
    s$run()
  }
}
checks <- function(s) count_rows(s, "sync_absence_checks")

test_that("G6.19, G6.21 and G6.23 three complete checks flag a record, and its return clears it", {
  s <- local_sync()
  s$provider$add(
    invented_activity(1, "2030-04-10 12:00:00"), invented_activity(2, "2030-04-11 12:00:00")
  )
  s$run()
  stored <- sql(s, "SELECT * FROM core_activities")
  gone <- s$provider$activities[["1"]]
  s$provider$activities[["1"]] <- NULL
  for (i in 1:3) {
    check_again(s)
    expect_equal(checks(s), i)
    expect_equal(sync_state(s)$absent_records, as.integer(i == 3))
  }
  # Nothing is deleted, and the detail that Garmin no longer has changes nothing.
  expect_equal(sql(s, "SELECT * FROM core_activities"), stored)
  expect_equal(count_rows(s, "core_activity_recordings"), 2)
  s$provider$add(gone)
  check_again(s)
  expect_equal(sync_state(s)$absent_records, 0)
  expect_equal(checks(s), 3)
  # If it disappears again, the count begins again.
  s$provider$activities[["1"]] <- NULL
  check_again(s, 2)
  expect_equal(sync_state(s)$absent_records, 0)
  check_again(s)
  expect_equal(sync_state(s)$absent_records, 1)
  expect_sound_sync(s)
})

test_that("G6.20 and G6.22 only complete checks of different times count", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-04-10 12:00:00"))
  crowded_day(s, "2030-04-12", 101:125)
  s$run(domains = "activities")
  s$time$pass(DAY)
  s$run(domains = "activities")
  s$provider$activities[["1"]] <- NULL
  # The second page fails, so the window was not read to its end.
  s$provider$answer <- function(request, number) {
    if (request$operation == "activity_list" && request$query$start == 20) respond("", 503L)
  }
  s$time$pass(31 * DAY)
  s$run(domains = "activities")
  expect_equal(checks(s), 0)
  # It is completed later. But a list that was read in two parts, with time between them, is no
  # proof that something is missing.
  s$provider$answer <- function(request, number) NULL
  s$time$pass(3600)
  s$run(domains = "activities")
  expect_equal(coverage(s, "activity_list", "2030-04-10")$outcome, "complete")
  expect_equal(checks(s), 0)
  # Several executions on the same day make one check, and recent reads make none.
  s$time$pass(31 * DAY)
  for (i in 1:4) {
    s$run(domains = "activities")
    s$time$pass(60)
  }
  expect_equal(checks(s), 1)
  # The same batch cannot count twice.
  expect_error(
    run_sql(s, "INSERT INTO sync_absence_checks SELECT * FROM sync_absence_checks"), "UNIQUE"
  )
})
