# What the independent review of M2.5 found. The first part has one test for each defect (R-01 to
# R-12), and each failed before the defect was removed. The second part protects rules that held,
# but that no test would have missed (R-13). The third part is the same for the second review
# (N-01 to N-05). The report of the milestone lists the findings.

# ---- Defects ---------------------------------------------------------------------------

test_that("R-01 an installation that is not set up fails as a whole and blames no item", {
  for (reason in c("integration_disabled", "configuration_invalid")) {
    s <- local_sync()
    s$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
    good <- s$open_client
    s$run()
    before <- sync_state(s)
    s$time$pass(DAY)
    sent <- s$provider$count()
    s$open_client <- function(limit, clock) garmin_abort(reason)
    # The second time shows that nothing was marked by the first.
    for (i in 1:2) {
      expect_equal(s$run()[1:2], list(state = "failed", reason = reason))
      expect_equal(s$provider$count(), sent)
      expect_equal(nrow(work_table(s, "state IN ('failed', 'review') OR attempts > 0")), 0)
      expect_equal(sync_state(s)$last_success_at, before$last_success_at)
    }
    # After the correction everything goes on, on the same day and without --retry.
    s$open_client <- good
    s$time$pass(600)
    expect_equal(s$run()$state, "finished")
    expect_equal(coverage(s, "sleep_daily", local_day(s$time$clock))$outcome, "complete")
    expect_equal(sync_state(s)$last_success_at, utc_text(s$time$wall))
    expect_sound_sync(s)
  }
})

test_that("R-01 the command reports an integration that is off as a failure", {
  s <- local_sync()
  enabled <- FALSE
  command <- function() {
    result <- run_sync_command(
      "--live", function() {
        garmin <- garmin_settings(s$key_file)
        garmin$enabled <- enabled
        list(config = test_config(dirname(s$path)), garmin = garmin,
             sync = list(settings = sync_settings(s$settings), problem = NULL))
      }, migrations_dir, definitions_dir, file.path(backend_root, ".."), live_authorized = TRUE,
      send = s$provider$send, clock = s$time$clock, decode = s$decode,
      check_decoder = function() TRUE, base = s$base
    )
    c(result["status"], jsonlite::parse_json(result$output)$execution[c("state", "reason")])
  }
  expect_equal(command(), list(status = 1L, state = "failed", reason = "integration_disabled"))
  expect_null(sync_state(s)$last_run$error)
  expect_true(is.na(sync_state(s)$last_success_at))
  enabled <- TRUE
  expect_equal(command()[1:2], list(status = 0L, state = "finished"))
  expect_equal(nrow(work_table(s, "state IN ('failed', 'review')")), 0)
})

test_that("R-02 values that newer, unusable data should have replaced are out of date", {
  s <- local_sync()
  s$provider$add(
    invented_activity(1, "2030-06-14 10:00:00"), invented_activity(2, "2030-06-13 10:00:00")
  )
  s$run()
  distance <- function() {
    sql(s, "SELECT a.distance_m AS m FROM core_activities a JOIN core_observations o
              USING (observation_id) WHERE o.identity_key = 'id:1'")$m
  }
  expect_equal(sync_state(s)$outdated_interpretations, 0)
  # The identifier is still there, and the local time cannot be read.
  s$provider$change("1", distance = 7777)
  s$provider$answer <- function(request, number) {
    if (request$operation %in% c("activity_list", "activity_detail")) {
      answer <- s$provider$ordinary(request)
      answer$body <- charToRaw(
        sub('startTimeLocal": ?"2030-06-14[^"]*"', 'startTimeLocal":"bad"', rawToChar(answer$body))
      )
      answer
    }
  }
  s$time$pass(DAY)
  s$run()
  expect_equal(distance(), 5000)
  found <- sync_state(s)
  expect_equal(found$outdated_interpretations, 1)
  # The day of the record that cannot be read is not said to be empty.
  day <- coverage(s, "activity_list", "2030-06-14")
  expect_equal(day$outcome, "complete")
  expect_true(is.na(day$records))
  expect_equal(coverage(s, "activity_list", "2030-06-13")$records, 1)

  # A usable answer settles both.
  s$provider$answer <- function(request, number) NULL
  s$time$pass(DAY)
  s$run()
  expect_equal(distance(), 7777)
  expect_equal(sync_state(s)$outdated_interpretations, 0)
  expect_equal(coverage(s, "activity_list", "2030-06-14")$records, 1)
  expect_equal(coverage(s, "activity_list", "2030-06-12")$records, 0)
})

test_that("R-03 a refused part of the history does not stop the latest days", {
  for (status in c(400L, 403L)) {
    s <- local_sync(settings = list(history_start = "2029-01-01"))
    answer_with(s, "hrv_daily", status, function(request) first_day(request) < "2029-06-01")
    for (i in 1:4) {
      s$run()
      s$time$pass(DAY)
    }
    s$run()
    found <- sync_state(s)$domains
    hrv <- found[found$operation == "hrv_daily", ]
    expect_equal(hrv$newest_day_read, local_day(s$time$clock), info = paste(status))
    expect_false(hrv$refused)
    # Each refused window was asked for once. What lies after them was read.
    asked <- s$provider$log[s$provider$log$operation == "hrv_daily", ]
    refused <- vapply(asked$path, function(path) first_day(list(path = path)), "") < "2029-06-01"
    expect_equal(anyDuplicated(asked$path[refused]), 0)
    expect_true(all(work_table(s, "state = 'failed'")$window_start < "2029-06-01"))
    expect_equal(coverage(s, "hrv_daily", "2029-07-01")$outcome, "complete")
    expect_sound_sync(s)
  }
})

test_that("R-03 some refused activities do not stop the others", {
  for (operation in c("activity_detail", "activity_file")) {
    s <- local_sync()
    activities_every(s, 3, 20)
    answer_with(s, operation, 403L, function(request) activity_of(request) %in% 2:5)
    # Several in a row end the reading of this kind for one execution, because Garmin could be
    # refusing all of them.
    s$run()
    expect_equal(sum(activity_of(list(path = s$provider$paths(operation))) %in% 2:5), 3)
    for (i in 1:3) {
      s$time$pass(DAY)
      s$run()
    }
    asked <- activity_of(list(path = s$provider$paths(operation)))
    expect_setequal(asked, 1:20)
    expect_equal(as.vector(table(asked)[c("2", "3", "4", "5")]), rep(1, 4))
    expect_equal(sync_state(s)$activities$with_file, 16)
    expect_sound_sync(s)
  }
})

test_that("R-03 a kind of data that Garmin does not allow is not asked for again, and it shows", {
  s <- local_sync()
  answer_with(s, "sleep_daily", 403L)
  for (i in 1:3) {
    expect_equal(s$run()[1:2], list(state = "finished", reason = "provider_refused"))
    s$time$pass(DAY)
  }
  expect_equal(s$provider$count("sleep_daily"), 1)
  found <- sync_state(s)
  expect_equal(found$domains$operation[found$domains$refused], "sleep_daily")
  expect_true(is.na(found$last_success_at))
  # Only the owner takes it up again.
  s$provider$answer <- function(request, number) NULL
  expect_true(is.na(s$run(retry = TRUE)$reason))
  expect_false(any(sync_state(s)$domains$refused))
  expect_equal(sync_state(s)$last_success_at, utc_text(s$time$wall))
})

test_that("R-04 a list whose second page always fails has an end too", {
  s <- local_sync(settings = list())
  for (i in 1:65) {
    s$provider$add(invented_activity(i, garmin_clock(SYNC_NOW - 13 * DAY + i * 8 * 3600),
                                     file = FALSE))
  }
  answer_with(s, "activity_list", 503L, function(request) request$query$start >= 20)
  asked <- function() sum(s$provider$log$offset >= 20, na.rm = TRUE)
  per_day <- integer()
  for (day in 1:6) {
    before <- asked()
    for (i in 1:6) {
      s$run("incremental", domains = "activities")
      s$time$pass(4 * 3600)
    }
    per_day <- c(per_day, asked() - before)
  }
  # Five attempts of up to three requests, and then one attempt for each new day.
  expect_equal(max(utils::tail(per_day, 3)), 3)
  expect_equal(work_table(s, "kind = 'window' AND state = 'failed'")$reason[1],
               "provider_unavailable")
  expect_gt(sync_state(s)$work$failed, 0)
})

test_that("R-05 a clock that is set back during an answer does not shorten the pause", {
  for (jump in c(-3600, -7000, 3600)) {
    s <- local_sync(settings = list())
    s$provider$answer <- function(request, number) {
      if (number == 2) {
        s$time$wall <- s$time$wall + jump
        respond("", 429L, `retry-after` = "7200")
      }
    }
    expect_equal(s$run()$reason, "cooldown")
    answered <- s$time$up
    s$time$pass(7100)
    expect_equal(s$run()$reason, "cooldown", info = paste(jump))
    expect_equal(s$provider$count(), 2)
    # And it does not become longer either.
    s$time$pass(answered + 7201 - s$time$up)
    s$run()
    expect_gt(s$provider$count(), 2)
  }
})

test_that("R-06 whether an activity has an item already is looked up in an index", {
  s <- local_sync()
  plan <- db_query(s$con, paste("EXPLAIN QUERY PLAN SELECT count(*)", DUE_ACTIVITIES),
                   "activity_detail", 1L, "")
  expect_match(plan$detail, "sync_work_entity (source_id=? AND operation=? AND identity_key=?)",
               fixed = TRUE, all = FALSE)
})

test_that("R-07 settings that leave no time for a file are refused", {
  expect_error(
    sync_settings(list(incremental_seconds = 300, shutdown_seconds = 120)),
    "too short for a token and one file", class = "superset_config_error"
  )
  expect_error(sync_settings(list(backfill_seconds = 200)), class = "superset_config_error")
  expect_equal(sync_settings(list(incremental_seconds = 300))$incremental_seconds, 300)
  # One request would only be enough for a token.
  for (name in c("run_requests", "hour_requests", "day_requests")) {
    expect_error(sync_settings(stats::setNames(list(1), name)), class = "superset_config_error")
  }
})

test_that("R-07 when a file does not fit any more, other work goes on", {
  s <- local_sync()
  s$own(function(sync) {
    sync$left_over <- 0
    ingest_transaction(sync$con, function() {
      add_activity(sync, "original_file", "id:1", "incremental", "2030-06-14")
      add_window(sync, "weight", c("2030-02-01", "2030-02-05"), "backfill")
    })
    expect_equal(next_provider(sync)$operation, "original_file")
    s$time$pass(time_left(sync) - 100)
    expect_equal(next_provider(sync)$operation, "weight")
    db_execute(sync$con, "UPDATE sync_work SET state = 'completed' WHERE operation = 'weight'")
    stopped <- tryCatch(next_provider(sync), sync_stop = identity)
    expect_equal(stopped$reason, "deadline")
  })
})

test_that("R-08 single activities are never replaced by everything", {
  for (domains in c("sleep", "activities,sleep")) {
    expect_error(parse_sync_arguments(c("--live", "--activities", "x", "--only", domains)),
                 "--activities can only be combined", class = "superset_config_error")
  }
  expect_equal(
    parse_sync_arguments(c("--live", "--activities", "x", "--only", "activities"))$action, "run"
  )
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
  s$run("incremental", domains = "sleep", activities = "1")
  expect_equal(s$provider$count(), 0)
})

test_that("R-09 a first lap that does not say when it began contradicts nothing", {
  rules <- load_identity_rules(definitions_dir)
  blocks <- decoded_file("a.zip")$report$recording$blocks
  begin <- 1262304000
  blocks$laps$fields$start_time$values <- begin + c(0, 900)
  blocks$samples$fields$timestamp$values <-
    begin + seq_along(blocks$samples$fields$timestamp$values) - 1
  activity <- list(
    start_utc = utc_text(begin + FIT_EPOCH), elapsed_duration_s = NA_real_,
    source_type_key = "running"
  )
  start <- function() {
    evidence <- recording_evidence(blocks)
    c(evidence$basis, check_identity(evidence, activity, rules)$evidence$start$result)
  }
  expect_equal(start(), c("lap", "pass"))
  blocks$laps$fields$start_time$values[1] <- NA
  expect_equal(start(), c("sample", "pass"))
  # A real difference is still one, also with this basis.
  activity$start_utc <- utc_text(begin + FIT_EPOCH - 900)
  expect_equal(start(), c("sample", "conflict"))
  blocks$samples$fields$timestamp$values[] <- NA
  expect_equal(recording_evidence(blocks)$start, NULL)
})

test_that("R-10 an execution that could not read the latest days is no success", {
  s <- local_sync()
  s$run()
  success <- sync_state(s)$last_success_at
  expect_equal(success, utc_text(s$time$wall))
  s$time$pass(DAY)
  s$provider$answer <- function(request, number) {
    if (request$operation != "token_exchange") respond("", 503L)
  }
  expect_equal(only_daily(s)[1:2], list(state = "finished", reason = "recent_days_unread"))
  # Everything waits now, so there is nothing to do.
  s$time$pass(60)
  sent <- s$provider$count()
  expect_equal(only_daily(s)[1:2], list(state = "finished", reason = "recent_days_unread"))
  expect_equal(s$provider$count(), sent)
  expect_equal(sync_state(s)[c("reason", "last_success_at")],
               list(reason = "recent_days_unread", last_success_at = success))

  # Files that nobody can decode here.
  t <- local_sync()
  t$decoder_available <- FALSE
  t$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
  expect_equal(t$run()[1:2], list(state = "finished", reason = "decoder_missing"))
  expect_true(is.na(sync_state(t)$last_success_at))
  t$decoder_available <- TRUE
  expect_true(is.na(t$run()$reason))
})

test_that("R-11 a day whose record the owner has deleted is not called empty", {
  s <- local_sync()
  s$provider$days$daily_summary <- c("2030-06-14", "2030-06-13")
  suppress(s, "daily_health", "date:2030-06-14")
  s$run()
  expect_equal(coverage(s, "daily_summary", "2030-06-13")$records, 1)
  for (day in c("2030-06-14", "2030-06-12")) {
    found <- coverage(s, "daily_summary", day)
    expect_equal(found$outcome, "complete")
    expect_true(is.na(found$records))
  }
  # Other windows had nothing like that.
  expect_equal(coverage(s, "daily_summary", "2030-05-01")$records, 0)
})

test_that("R-12 a restart is recognized, also if the computer is on for longer than before", {
  s <- local_sync()
  s$time$up <- 300
  answer_with(s, "hrv_daily", 429L, `retry-after` = "86000")
  expect_equal(s$run()$reason, "cooldown")
  s$provider$answer <- function(request, number) NULL
  # Switched off for a day, and started for a minute more than the last time.
  s$time$wall <- SYNC_NOW + 1.1 * DAY
  s$time$up <- 360
  s$time$boot <- "second start"
  expect_equal(s$run()$state, "finished")
  # The text of the system stays the same as long as the computer runs, and is no identity.
  expect_match(computer_boot(), "^[0-9A-Fa-f-]{36}$")
  expect_equal(computer_boot(), sync_clock()$boot())
})
