# What the independent review of M2.5 found. The first part has one test for each defect (R-01 to
# R-12), and each failed before the defect was removed. The second part protects rules that held,
# but that no test would have missed (R-13). The third part is the same for the second review
# (N-01 to N-05). The report of the milestone lists the findings.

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
    s$time$pass(DAY)
    run(s)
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
    days(5)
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
