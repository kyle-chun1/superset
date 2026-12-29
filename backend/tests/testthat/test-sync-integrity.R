# Findings of the Duet audit that need a whole synchronization to show: F01 (a clock that was
# ahead), F02 (damaged records) and Q04 (values that are out of date).

one_activity <- function(env = parent.frame()) {
  s <- local_sync(env, settings = list())
  s$provider$add(invented_activity(1, "2030-06-14 12:00:00", file = FALSE))
  s$list <- function() s$run("incremental", domains = "activities")
  s$distance <- function() sql(s, "SELECT distance_m AS d FROM core_activities")$d
  s
}
damage_list <- function(s, from = "5000", to = "9000") {
  run_sql(s, "UPDATE raw_record_revisions SET payload = replace(payload, '%s', '%s')
              WHERE raw_record_id IN (SELECT raw_record_id FROM raw_records
                                      WHERE operation = 'activity_list')", from, to)
}

test_that("F01 a clock that was ahead does not keep later changes out", {
  # The clock is wrong for a whole execution, or jumps while an answer is on its way.
  for (during in c(FALSE, TRUE)) {
    for (restart in c(FALSE, TRUE)) {
      s <- one_activity()
      ahead <- if (during) 400 * DAY else 20 * 3600
      if (during) {
        s$provider$answer <- function(request, number) {
          if (request$operation == "activity_list" && s$time$wall < SYNC_NOW + DAY) {
            s$time$wall <- s$time$wall + ahead
          }
          NULL
        }
      } else {
        s$time$wall <- s$time$wall + ahead
      }
      s$list()
      expect_gt(max(sql(s, "SELECT retrieved_at_utc AS t FROM raw_retrievals")$t),
                utc_text(SYNC_NOW + 19 * 3600))
      s$provider$answer <- function(request, number) NULL
      used <- nrow(requests_table(s))
      s$time$wall <- SYNC_NOW + 600
      if (restart) {
        s$time$boot <- "second start"
        s$time$up <- 5
      }
      s$provider$change("1", distance = 6000)
      s$list()
      info <- paste(during, restart)
      expect_equal(s$distance(), 6000, info = info)
      expect_equal(unique(sql(s, "SELECT arrival FROM raw_record_revisions")$arrival), "in_order")
      # The requests before the correction still count.
      expect_equal(sum(requests_used(s$con, s$time$wall)$day), nrow(requests_table(s)), info = info)
      expect_gt(nrow(requests_table(s)), used)
      # And back again: each reading is newer than the one before.
      s$provider$change("1", distance = 5000)
      s$time$pass(60)
      s$list()
      expect_equal(s$distance(), 5000, info = info)
      expect_sound_sync(s)
      expect_sound_raw_layer(s)
    }
  }
})

test_that("F02 a damaged record is shown as out of date until it is read again", {
  for (change in list(NULL, 6000)) {
    s <- one_activity()
    s$list()
    expect_equal(sync_state(s)$outdated_interpretations, 0)
    damage_list(s)
    s$run("local")
    expect_equal(s$distance(), 5000)
    expect_equal(sync_state(s)$outdated_interpretations, 1)
    expect_equal(work_table(s, "kind = 'interpret' AND state <> 'completed'")$reason,
                 "payload_damaged")
    # The lookback reads it again. Garmin sends the same, or something new.
    if (!is.null(change)) s$provider$change("1", distance = change)
    s$time$pass(3600)
    s$list()
    expect_equal(s$distance(), c(change, 5000)[1])
    expect_equal(sync_state(s)$outdated_interpretations, 0)
    # The damaged text is still there, as evidence.
    expect_equal(sum(!vapply(sql(s, "SELECT raw_revision_id AS id FROM raw_record_revisions")$id,
                             function(id) payload_intact(s$con, id), TRUE)), 1)
  }
})

test_that("F02 the same content after damage is no reason to download the file again", {
  s <- one_activity()
  s$provider$change("1", file = TRUE)
  s$run("incremental", domains = c("activities", "recordings"))
  expect_equal(s$provider$count("activity_file"), 1)
  damage_list(s)
  s$time$pass(3600)
  s$run("incremental", domains = c("activities", "recordings"))
  expect_equal(s$provider$count("activity_file"), 1)
  # If the earlier state is not known any more and something is new, it may be another recording.
  damage_list(s)
  s$provider$change("1", name = "SYNTHETIC RENAMED")
  s$time$pass(3600)
  s$run("incremental", domains = c("activities", "recordings"))
  expect_equal(s$provider$count("activity_file"), 2)
})

test_that("F02 a changed hash alone is no reason to download the file again", {
  s <- one_activity()
  s$provider$change("1", file = TRUE)
  s$run("incremental", domains = c("activities", "recordings"))
  run_sql(s, "UPDATE raw_record_revisions SET payload_sha256 = '%s' WHERE raw_record_id IN
    (SELECT raw_record_id FROM raw_records WHERE operation = 'activity_list')", strrep("0", 64))
  s$time$pass(3600)
  s$run("incremental", domains = c("activities", "recordings"))
  expect_equal(s$provider$count("activity_file"), 1)
})

test_that("F02 a window whose saved pages were damaged is read from its start again", {
  # Another date, or text that is not even JSON any more. The third is the control.
  for (to in c("04-12", '04-10"', "04-10")) {
    s <- local_sync(settings = list(history_start = "2030-04-01"))
    for (i in 1:20) s$provider$add(invented_activity(i, "2030-04-10 15:00:00", file = FALSE))
    for (i in 21:25) s$provider$add(invented_activity(i, "2030-04-11 15:00:00", file = FALSE))
    s$provider$answer <- function(request, number) {
      if (request$operation == "activity_list" && request$query$start == 20) invented_break()
      NULL
    }
    s$run("backfill", domains = "activities")
    expect_equal(count_rows(s, "raw_record_revisions"), 20)
    run_sql(s, "PRAGMA ignore_check_constraints = 1")
    run_sql(s, "UPDATE raw_record_revisions SET payload = replace(payload, '04-10', '%s')", to)
    run_sql(s, "PRAGMA ignore_check_constraints = 0")
    s$provider$answer <- function(request, number) NULL
    s$time$pass(DAY)
    expect_equal(s$run("backfill", domains = "activities")$state, "finished", info = to)
    for (day in list(c("2030-04-10", 20), c("2030-04-11", 5), c("2030-04-12", 0))) {
      found <- coverage(s, "activity_list", day[1])
      expect_equal(c(found$outcome, found$records), c("complete", day[2]), info = paste(to, day[1]))
    }
    # The pages before are only asked for again if there is a reason.
    first <- sum(s$provider$log$operation == "activity_list" & s$provider$log$offset == 0 &
                   s$provider$log$from <= "2030-04-10" & s$provider$log$to >= "2030-04-10")
    expect_equal(first, if (to == "04-10") 1 else 2, info = to)
  }
})

test_that("F02 a damaged date is no evidence that a record has disappeared", {
  # Another date, or text that is not even JSON any more.
  for (to in c("05-05", "05-07", "05-05\"")) {
    s <- local_sync(settings = list(history_start = "2030-05-01"))
    s$provider$days$daily_summary <- c("2030-05-05", "2030-05-06")
    s$run(domains = "daily")
    s$provider$days$daily_summary <- "2030-05-06"
    run_sql(s, "PRAGMA ignore_check_constraints = 1")
    run_sql(s, "UPDATE raw_record_revisions SET payload = replace(payload, '05-05', '%s')", to)
    run_sql(s, "PRAGMA ignore_check_constraints = 0")
    s$time$pass(31 * DAY)
    expect_equal(s$run("reconciliation", domains = "daily")$state, "finished", info = to)
    expect_equal(count_rows(s, "sync_absence_checks"), if (to == "05-05") 1 else 0, info = to)
  }
})

test_that("Q04 a value is out of date also if only the detail of the activity is stored", {
  s <- one_activity()
  s$run("incremental", activities = "1", domains = "activities")
  expect_equal(sql(s, "SELECT operation FROM raw_records")$operation, "activity_detail")
  run_sql(s, "UPDATE raw_record_revisions SET payload = replace(payload, '5000', '9000')")
  s$run("local")
  expect_equal(s$distance(), 5000)
  expect_equal(sync_state(s)$outdated_interpretations, 1)
})
