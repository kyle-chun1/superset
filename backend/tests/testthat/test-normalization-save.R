test_that("one form or both, in any order, make one activity with the same result", {
  arrange <- list(
    c("list"), c("detail"), c("list", "detail"), c("detail", "list"),
    c("list", "list", "detail", "detail"), c("detail", "list", "detail")
  )
  snapshots <- vapply(arrange, function(order) {
    store <- local_store()
    for (minute in seq_along(order)) {
      if (order[minute] == "list") save_list(store, minute) else save_detail(store, minute)
      normalize(store)
    }
    expect_equal(count_rows(store, "core_observations"), 1)
    expect_equal(count_rows(store, "core_activities"), 1)
    # Both raw forms stay apart.
    expect_equal(count_rows(store, "raw_records"), length(unique(order)))
    expect_sound_canonical_layer(store)
    utils::tail(versions(store)$snapshot, 1)
  }, "")
  expect_length(unique(snapshots), 1)
})

test_that("each field reaches its column with its own unit", {
  store <- local_store()
  save_list(
    store, 1, avgStrideLength = "250", avgGroundContactTime = "245", avgVerticalOscillation = "9.7",
    averageRunningCadenceInStepsPerMinute = "170", avgPower = "300", normPower = "310",
    calories = "400", bmrCalories = "50", averageSpeed = "3.3", avgGradeAdjustedSpeed = "3.4",
    movingDuration = "1400", elapsedDuration = "1600", minElevation = "-12.5", lapCount = "5",
    endTimeGMT = quoted("2030-01-01 12:26:40"), activityName = quoted("SYNTHETIC run"),
    activityTrainingLoad = "99", vO2MaxValue = "50", avgVerticalRatio = "8"
  )
  save_detail(
    store, 2, metadataDTO.manualActivity = "false", metadataDTO.trimmed = "true",
    summaryDTO.minHR = "90", summaryDTO.averageMovingSpeed = "3.6",
    timeZoneUnitDTO.timeZone = quoted("America/New_York")
  )
  normalize(store)
  row <- current(store)
  expected <- list(
    external_id = "5", activity_type = "running", source_type_key = "running",
    name = "SYNTHETIC run", start_utc = "2030-01-01T12:00:00Z", end_utc = "2030-01-01T12:26:40Z",
    start_local = "2030-01-01T07:00:00", local_date = "2030-01-01",
    time_zone = "America/New_York", utc_offset_s = -18000L, zone_basis = "source_zone",
    duration_s = 1500.25, moving_duration_s = 1400, elapsed_duration_s = 1600,
    distance_m = 5000.5, avg_speed_mps = 3.3, energy_kcal = 400, basal_energy_kcal = 50,
    min_elevation_m = -12.5, min_hr_bpm = 90, lap_count = 5L, is_manual = 0L, is_trimmed = 1L
  )
  expect_equal(row[names(expected)], expected)
  expect_true(is.na(row$avg_hr_bpm))
  running <- current(store, "core_running_activities")
  expect_equal(
    running[!is.na(running)],
    list(
      observation_id = 1L, avg_cadence_spm = 170, avg_stride_length_m = 2.5,
      avg_ground_contact_s = 0.245, avg_vertical_oscillation_m = 0.097,
      avg_grade_adjusted_speed_mps = 3.4, avg_power_w = 300, normalized_power_w = 310
    )
  )
  expect_equal(nrow(statuses(store)), 0)
  # The values without a unit stay in the raw layer only.
  expect_no_match(versions(store)$snapshot[1], "training_load|vo2|vertical_ratio")
  expect_sound_canonical_layer(store)
})

test_that("only runs get the running extension", {
  store <- local_store()
  types <- c("running", "trail_running", "cycling", "road_cycling", "yoga")
  for (i in seq_along(types)) {
    save_list(store, i, id = as.character(i), activityType.typeKey = quoted(types[i]),
              averageRunningCadenceInStepsPerMinute = "170")
  }
  save_list(store, 6, id = "6", activityType.typeKey = "null")
  normalize(store)
  rows <- sql(store, "SELECT activity_type AS type, source_type_key AS key, distance_m,
      observation_id IN (SELECT observation_id FROM core_running_activities) AS runs
    FROM core_activities ORDER BY external_id")
  expect_equal(rows$type, c("running", "running", "cycling", "cycling", "unknown", "unknown"))
  expect_equal(rows$key, c(types, NA))
  expect_equal(rows$runs, c(1, 1, 0, 0, 0, 0))
  # An unknown type keeps its common measurements.
  expect_equal(rows$distance_m, rep(5000.5, 6))
  # A corrected type removes the extension, and the old version keeps it.
  save_list(store, 7, id = "1", activityType.typeKey = quoted("cycling"),
            averageRunningCadenceInStepsPerMinute = "170")
  normalize(store)
  expect_equal(count_rows(store, "core_running_activities"), 1)
  expect_match(versions(store)$snapshot[1], '"avg_cadence_spm":170', fixed = TRUE)
  expect_sound_canonical_layer(store)
})

test_that("a disagreement is unresolved until the source resolves it, and stays in history", {
  store <- local_store()
  save_list(store, 1)
  normalize(store)
  save_detail(store, 2, summaryDTO.distance = "5010")
  expect_equal(normalize(store)$outcome, "changed")
  expect_true(is.na(current(store)$distance_m))
  # Fields that agree are not affected.
  expect_equal(current(store)$duration_s, 1500.25)
  expect_equal(statuses(store), data.frame(
    metric = "activity.distance", status = "unresolved", reason = "source_disagreement"
  ))
  lineage <- "SELECT version_number AS n, operation, json_extract(payload, '$.distance') AS list_m,
      json_extract(payload, '$.summaryDTO.distance') AS detail_m
    FROM core_observation_lineage JOIN core_observation_versions USING (observation_version_id)
    JOIN raw_record_revisions USING (raw_revision_id) JOIN raw_records USING (raw_record_id)
    ORDER BY 1, 2 DESC"
  before <- versions(store)
  expect_sound_canonical_layer(store)

  save_list(store, 3, distance = "5010")
  normalize(store)
  expect_equal(current(store)$distance_m, 5010)
  expect_equal(nrow(statuses(store)), 0)
  after <- versions(store)
  expect_equal(after$cause, c("initial", "source_revision", "source_revision"))
  expect_equal(after[1:2, ], before)
  expect_match(after$snapshot[2], "source_disagreement")
  # The old versions still lead to the revisions they were made from.
  expect_equal(sql(store, lineage), data.frame(
    n = c(1L, 2L, 2L, 3L, 3L),
    operation = paste0("activity_", c("list", "list", "detail", "list", "detail")),
    list_m = c(5000.5, 5000.5, NA, 5010, NA), detail_m = c(NA, NA, 5010, NA, 5010)
  ))
  expect_sound_canonical_layer(store)
})

test_that("a field-level problem costs one field, and the reason is kept", {
  store <- local_store()
  save_list(
    store, 1, averageHR = quoted("150"), maxHR = "-1", minElevation = "1e400", calories = "null",
    distance = "0", elevationGain = "{}", duration = "null", lapCount = "1e19",
    endTimeGMT = quoted("2030-01-01 11:00:00"), avgPower = "0"
  )
  expect_equal(normalize(store)$outcome, "created")
  row <- current(store)
  expect_identical(row$distance_m, 0)
  expect_identical(current(store, "core_running_activities")$avg_power_w, 0)
  expect_equal(statuses(store), data.frame(
    metric = paste0("activity.", c(
      "avg_hr", "duration", "elevation_gain", "end_utc", "energy", "lap_count", "max_hr",
      "min_elevation"
    )),
    status = c(
      "invalid", "source_null", "invalid", "invalid", "source_null", "invalid", "invalid", "invalid"
    ),
    reason = c(
      "number_as_text", "null_in_source", "type", "before_start", "null_in_source", "whole",
      "negative", "not_finite"
    )
  ))
  # Too large and not whole have the same reason.
  save_list(store, 2, lapCount = "1.5")
  normalize(store)
  expect_equal(statuses(store), data.frame(
    metric = "activity.lap_count", status = "invalid", reason = "whole"
  ))
  expect_sound_canonical_layer(store)
})

test_that("only an expected field gets a row for being absent", {
  store <- local_store()
  ingest(store, "activity_list", '[{"activityId":5,"startTimeLocal":"2030-01-01 07:00:00"}]')
  ingest(store, "daily_summary", daily_page(daily_day()))
  normalize(store)
  expect_equal(statuses(store), data.frame(
    metric = c("activity.duration", "activity.start_utc", "daily_health.steps"),
    status = "absent", reason = "not_in_source"
  ))
  expect_equal(current(store)$zone_basis, "none")
  expect_true(is.na(current(store)$utc_offset_s))
  # A day nobody read has no row at all.
  expect_equal(count_rows(store, "core_daily_health"), 1)
})

test_that("a record without identity or required time makes no observation", {
  store <- local_store()
  ingest(store, "activity_list", json_list(
    list_activity("1", startTimeLocal = "null"),
    list_activity("2", startTimeLocal = quoted("2030-02-30 07:00:00")), list_activity("null"),
    list_activity("3", activityName = '"SYNTHETIC","activityName":"x"')
  ))
  ingest(store, "daily_summary", daily_page(daily_day("2030-02-30")))
  ingest(store, "weight", '[{"calendarDate":"2030-01-01","weight":70}]')
  result <- normalize(store)
  expect_equal(result$identity_key, c("id:1", "id:2", "id:3"))
  expect_equal(unique(result$reason), "no_usable_revision")
  expect_equal(count_rows(store, "core_observations"), 0)

})

test_that("two different local starts leave the date empty, in any order", {
  detail <- function(store, minute) {
    save_detail(store, minute, summaryDTO.startTimeLocal = quoted("2030-01-02T07:00:00"),
                timeZoneUnitDTO.timeZone = quoted("America/New_York"))
  }
  orders <- list(
    function(store) {
      save_list(store, 1)
      normalize(store)
      detail(store, 2)
    },
    function(store) {
      detail(store, 1)
      normalize(store)
      save_list(store, 2)
    },
    function(store) {
      save_list(store, 1)
      detail(store, 2)
    }
  )
  snapshots <- vapply(orders, function(arrive) {
    store <- local_store()
    arrive(store)
    normalize(store)
    row <- current(store)
    expect_true(is.na(row$start_local) && is.na(row$local_date) && is.na(row$utc_offset_s))
    expect_equal(row$zone_basis, "conflict")
    # What both forms agree on stays.
    expect_equal(c(row$distance_m, row$duration_s), c(5000.5, 1500.25))
    expect_equal(statuses(store), data.frame(
      metric = "activity.start_local", status = "unresolved", reason = "source_disagreement"
    ))
    expect_sound_canonical_layer(store)
    snapshot <- utils::tail(versions(store)$snapshot, 1)
    save_list(store, 5, startTimeLocal = quoted("2030-01-02 07:00:00"))
    normalize(store)
    expect_equal(current(store)$local_date, "2030-01-02")
    expect_equal(nrow(statuses(store)), 0)
    snapshot
  }, "")
  expect_length(unique(snapshots), 1)
})

test_that("nothing of an earlier interpretation remains in the current row", {
  store <- local_store()
  save_list(store, 1)
  normalize(store)
  expect_equal(current(store)$utc_offset_s, -18000)
  # Ten days apart is not an offset.
  save_list(store, 2, startTimeLocal = quoted("2029-12-22 07:00:00"))
  normalize(store)
  expect_true(is.na(current(store)$utc_offset_s))
  expect_sound_canonical_layer(store)
})

test_that("a quarantined or late revision does not replace a good one", {
  store <- local_store()
  save_list(store, 10, distance = "1")
  normalize(store)
  save_list(store, 11, distance = "2", startTimeLocal = "null")
  expect_equal(normalize(store)$outcome, "unchanged")
  save_list(store, 5, distance = "3")
  expect_equal(normalize(store)$outcome, "unchanged")
  expect_equal(current(store)$distance_m, 1)
  save_list(store, 12, distance = "4")
  expect_equal(normalize(store)$outcome, "changed")
  expect_equal(current(store)$distance_m, 4)
  expect_sound_canonical_layer(store)
})

test_that("daily health keeps the provider's day, scales and offsets", {
  store <- local_store()
  # New York, March 10, 2030: the day begins at -5 and ends at -4 hours.
  ingest(store, "daily_summary", daily_page(daily_day(
    "2030-03-10", movement.steps.value = "0", movement.steps.distanceInMeters = "3810.5",
    movement.floorsAscended.value = "7", heartRate.restingValue = "50", stress.avgLevel = "25",
    bodyBattery.minValue = "0", intensityMinutes.moderate = "30", intensityMinutes.goal = "150",
    calories.burnedTotal = "2000", respiration.avgValue = "15", includesActivityData = "false",
    wellnessChronology.startTimestampGmt = quoted("2030-03-10T05:00:00.0"),
    wellnessChronology.startTimestampLocal = quoted("2030-03-10T00:00:00.0"),
    wellnessChronology.endTimestampGmt = quoted("2030-03-11T03:59:00Z"),
    wellnessChronology.endTimestampLocal = quoted("2030-03-10T23:59:00")
  )))
  normalize(store)
  row <- current(store, "core_daily_health")
  expect_equal(row[!is.na(row)], list(
    observation_id = 1L, domain = "daily_health", local_date = "2030-03-10",
    covered_from_utc = "2030-03-10T05:00:00Z", covered_to_utc = "2030-03-11T03:59:00Z",
    utc_offset_start_s = -18000L, utc_offset_end_s = -14400L, includes_activity = 0L, steps = 0L,
    step_distance_m = 3810.5, floors_ascended = 7, resting_hr_bpm = 50, moderate_intensity_min = 30,
    stress_avg = 25, body_battery_min = 0
  ))
  expect_equal(nrow(statuses(store)), 0)
  expect_sound_canonical_layer(store)
})

test_that("sleep and weight are normalized as documented, and HRV waits", {
  store <- local_store()
  ingest(store, "sleep_daily", json_list(json_object(
    calendarDate = quoted("2030-01-02"), sleepTimeSeconds = "27000", remSleepSeconds = "0",
    napTimeSeconds = "null", deviceRemCapable = "false", sleepWindowConfirmationType = quoted("x"),
    sleepStartTimestampGMT = "1893499200000", avgHeartRate = "50"
  )))
  ingest(store, "weight", '[
    {"calendarDate":"2030-01-01","timestampGMT":1893499200500,"weight":70.25,"bodyFat":20},
    {"calendarDate":"2030-01-01","timestampGMT":1893499201500,"weight":0}]')
  ingest(store, "hrv_daily", '{"hrvSummaries":[{"calendarDate":"2030-01-02","lastNightAvg":50}]}')
  result <- normalize(store)
  expect_false("hrv_daily" %in% result$domain)
  sleep <- current(store, "core_sleep_sessions")
  expect_equal(sleep[c("sleep_date", "sleep_s", "rem_s", "rem_capable")], list(
    sleep_date = "2030-01-02", sleep_s = 27000, rem_s = NA_real_, rem_capable = 0L
  ))
  body <- sql(store, "SELECT * FROM core_body_measurements ORDER BY measured_at_utc")
  expect_equal(body$measured_at_utc, c("2030-01-01T12:00:00Z", "2030-01-01T12:00:01Z"))
  expect_equal(body$body_mass_kg, c(70.25, NA))
  expect_equal(statuses(store), data.frame(
    metric = c("body.mass", "sleep.naps", "sleep.rem"),
    status = c("invalid", "source_null", "not_applicable"),
    reason = c("positive", "null_in_source", "device_not_rem_capable")
  ))
  # A device that can detect REM sleep, and found none.
  ingest(store, "sleep_daily", json_list(json_object(
    calendarDate = quoted("2030-01-03"), remSleepSeconds = "0", deviceRemCapable = "true"
  )))
  normalize(store)
  expect_identical(
    sql(store, "SELECT rem_s FROM core_sleep_sessions WHERE sleep_date = '2030-01-03'")$rem_s, 0
  )
  # Sleep and HRV need no daily record, and HRV stays in the raw layer.
  expect_equal(count_rows(store, "core_daily_health"), 0)
  expect_equal(sql(store, "SELECT count(*) AS n FROM raw_records WHERE domain = 'hrv_daily'")$n, 1)
  expect_sound_canonical_layer(store)
})

# ---- History and repetition -------------------------------------------------------

test_that("an earlier version can be read exactly as it was", {
  store <- local_store()
  save_list(store, 1, distance = "5000.123456789012", averageHR = "null")
  normalize(store)
  reference <- sql(store, "SELECT current_version_id AS id FROM core_observations")$id
  save_list(store, 2, distance = "6000", averageHR = "150")
  normalize(store)
  save_detail(store, 3, summaryDTO.distance = "1", summaryDTO.averageHR = "151")
  normalize(store)

  saved <- sql(store, "SELECT * FROM core_observation_versions
    WHERE observation_version_id = %d", reference)
  values <- jsonlite::fromJSON(saved$snapshot)
  expect_identical(values$values$core_activities$distance_m, 5000.123456789012)
  expect_equal(values$statuses$activity.avg_hr$status, "source_null")
  expect_equal(sha256_text(saved$snapshot), saved$snapshot_sha256)
  payload <- sql(store, "SELECT payload FROM core_observation_lineage
    JOIN raw_record_revisions USING (raw_revision_id)
    WHERE observation_version_id = %d", reference)$payload
  expect_length(payload, 1)
  expect_match(payload, '"distance":5000.123456789012', fixed = TRUE)
  # The present interpretation is another one.
  expect_true(is.na(current(store)$distance_m))
  expect_gt(sql(store, "SELECT current_version_id AS id FROM core_observations")$id, reference)
  expect_sound_canonical_layer(store)
})

test_that("repetition writes nothing", {
  store <- local_store()
  save_list(store, 1)
  save_detail(store, 2)
  ingest(store, "daily_summary", daily_page(daily_day()), 3)
  normalize(store)
  tables <- grep("^core_|metrics", table_names(store$con), value = TRUE)
  dump <- function() lapply(tables, function(t) DBI::dbReadTable(store$con, t))
  before <- dump()
  expect_equal(normalize(store)$outcome, c("unchanged", "unchanged"))
  # The same answers again, and a change in a field without a column.
  save_list(store, 4)
  save_list(store, 5, steps = "7000")
  expect_equal(normalize(store)$outcome, c("unchanged", "unchanged"))
  expect_equal(dump(), before)
})

test_that("a batch normalizes only what it read", {
  store <- local_store()
  save_list(store, 1, id = "1")
  batch <- save_list(store, 2, id = "2")$batch_id
  result <- normalize_batch(store$con, store$rules, batch)
  expect_equal(result$identity_key, "id:2")
  expect_equal(result$outcome, "created")
  expect_equal(count_rows(store, "core_observations"), 1)
})

test_that("new rules make a new version only where the result differs", {
  store <- local_store()
  save_list(store, 1, id = "1", averageHR = "150")
  save_list(store, 2, id = "2")
  normalize(store)
  before <- versions(store)
  dir <- local_dir()
  file.copy(definitions_dir, dir, recursive = TRUE)
  dir <- file.path(dir, "definitions")
  dir.create(file.path(dir, "dictionary", "2"))
  file.copy(
    list.files(
      file.path(dir, "dictionary", "1"), full.names = TRUE
    ), file.path(dir, "dictionary", "2")
  )
  file <- file.path(dir, "dictionary", "2", "activity.json")
  text <- paste(readLines(file), collapse = "\n")
  # Invented: the new version maps the average heart rate to the lowest one.
  text <- sub("core_activities.avg_hr_bpm", "core_activities.min_hr_bpm_", text, fixed = TRUE)
  text <- sub("core_activities.min_hr_bpm\"", "core_activities.avg_hr_bpm\"", text, fixed = TRUE)
  text <- sub("min_hr_bpm_", "min_hr_bpm", text, fixed = TRUE)
  writeLines(text, file)
  newer <- load_rules(dir, dictionary = "2")
  expect_equal(normalize(store, newer)$outcome, c("changed", "unchanged"))
  after <- versions(store)
  expect_equal(after[1:2, ], before)
  expect_equal(after$cause, c("initial", "initial", "rules_changed"))
  used <- sql(store, "SELECT dictionary FROM core_observation_versions
    JOIN meta_pipeline_versions USING (pipeline_version_id) ORDER BY observation_version_id")
  expect_equal(used$dictionary, c("1", "1", "2"))
  expect_equal(
    sql(store, "SELECT min_hr_bpm AS x FROM core_activities WHERE external_id = '1'")$x, 150
  )
  # A metric keeps the version in which it first appeared.
  expect_equal(unique(sql(store, "SELECT since FROM meta_metrics")$since), "1")
})

test_that("a field that new validation rules accept is recovered", {
  store <- local_store()
  newer <- store$rules
  # The first rules refuse any distance above 5 km.
  store$rules$versions$validation <- "garmin-validation/0"
  store$rules$validate <- function(payload, ...) {
    result <- validate_record(payload, ...)
    if (payload$distance > 5000) {
      result$issues <- rbind(result$issues, issue("distance", "negative"))
      result$outcome <- "partial"
    }
    result
  }
  save_list(store, 1)
  normalize(store)
  expect_equal(statuses(store)$status, "invalid")
  expect_equal(normalize(store, newer)$outcome, "changed")
  expect_equal(current(store)$distance_m, 5000.5)
  expect_equal(versions(store)$cause, c("initial", "rules_changed"))
})

test_that("a batch under new validation rules still compares both forms", {
  store <- local_store()
  save_list(store, 1, distance = "100")
  save_detail(store, 2, summaryDTO.distance = "200", summaryDTO.minHR = "50")
  normalize(store)
  store$rules$versions$validation <- "garmin-validation/test"
  batch <- save_list(store, 3, distance = "101")$batch_id
  normalize_batch(store$con, store$rules, batch)
  expect_true(is.na(current(store)$distance_m))
  expect_equal(current(store)$min_hr_bpm, 50)
  expect_equal(statuses(store)$reason, "source_disagreement")
  expect_sound_canonical_layer(store)
})

test_that("a new version names the rules when they alone explain it", {
  store <- local_store()
  save_list(store, 1, averageHR = "150")
  normalize(store)
  # A new revision without any effect, and then new rules.
  save_list(store, 2, averageHR = "150", steps = "7000")
  normalize(store)
  change <- function(label) {
    newer <- store$rules
    newer$versions$normalization <- label
    metrics <- newer$dictionary$domains$activity$metrics
    drop <- vapply(metrics, function(m) m$metric == "activity.avg_hr", TRUE)
    newer$dictionary$domains$activity$metrics <- metrics[!drop]
    newer
  }
  normalize(store, change("test/2"))
  expect_true(is.na(current(store)$avg_hr_bpm))
  # New rules and an effective revision together.
  save_list(store, 3, averageHR = "150", distance = "9")
  normalize(store, store$rules)
  expect_equal(versions(store)$cause, c("initial", "rules_changed", "source_revision"))
  expect_sound_canonical_layer(store)
})

# ---- Suppression, failure and races -----------------------------------------------

test_that("a suppressed observation does not come back from what is stored", {
  store <- local_store()
  save_list(store, 1)
  ingest(store, "daily_summary", daily_page(daily_day("2030-01-01"), daily_day("2030-01-02")))
  suppress(store, "activity", "id:5")
  suppress(store, "daily_health", "date:2030-01-01")
  result <- normalize(store)
  expect_equal(result$outcome, c("suppressed", "suppressed", "created"))
  expect_equal(count_rows(store, "core_observations"), 1)
  expect_equal(count_rows(store, "core_activities"), 0)
  expect_sound_canonical_layer(store)
})

test_that("a failure in one observation leaves it, the raw layer and the others intact", {
  store <- local_store()
  save_list(store, 1, id = "1")
  normalize(store)
  save_list(store, 2, id = "1", distance = "9")
  save_list(store, 3, id = "2")
  run_sql(store, "CREATE TRIGGER stop_here BEFORE UPDATE ON core_activities
    BEGIN SELECT raise(ABORT, 'SYNTHETIC'); END")
  raw <- DBI::dbReadTable(store$con, "raw_record_revisions")
  result <- normalize(store)
  expect_equal(result$outcome, c("failed", "created"))
  expect_equal(result$reason, c("database_failure", NA))
  expect_equal(DBI::dbReadTable(store$con, "raw_record_revisions"), raw)
  expect_equal(
    sql(store, "SELECT distance_m FROM core_activities ORDER BY external_id")[[1]],
    c(5000.5, 5000.5)
  )
  expect_sound_canonical_layer(store)
  run_sql(store, "DROP TRIGGER stop_here")
  expect_equal(normalize(store)$outcome, c("changed", "unchanged"))
  expect_sound_canonical_layer(store)
})

test_that("an interpretation of replaced inputs is never saved", {
  original <- interpret
  withr::defer(assign("interpret", original, envir = globalenv()))
  store <- local_store()
  save_list(store, 1)
  calls <- new.env()
  # Another process saves a page while the first interpretation is being made.
  race <- function(times) {
    calls$n <- 0
    assign("interpret", function(...) {
      result <- original(...)
      calls$n <- calls$n + 1
      if (calls$n <= times) {
        save_list(store, 10 * times + calls$n, distance = as.character(times * calls$n))
      }
      result
    }, envir = globalenv())
  }
  race(1)
  expect_equal(normalize(store)$outcome, "created")
  expect_equal(calls$n, 2)
  expect_equal(current(store)$distance_m, 1)
  expect_equal(nrow(versions(store)), 1)
  race(NORMALIZATION_ATTEMPTS)
  result <- normalize(store)
  expect_equal(c(result$outcome, result$reason), c("failed", "stale_input"))
  expect_equal(current(store)$distance_m, 1)
  expect_sound_canonical_layer(store)
})

# ---- Constraints ------------------------------------------------------------------

test_that("the canonical tables refuse impossible rows", {
  store <- local_store()
  save_list(store, 1)
  ingest(store, "daily_summary", daily_page(daily_day()))
  normalize(store)
  refuse <- function(...) {
    expect_error(
      run_sql(store, ...), "constraint failed|cannot store", info = ..1
    )
  }
  day <- sql(store, "SELECT observation_id AS id FROM core_daily_health")$id
  # An activity is not a day, and a child needs its parent.
  refuse("INSERT INTO core_activities
    (observation_id, activity_type, start_local, local_date, zone_basis)
    VALUES (%d, 'running', '2030-01-01T07:00:00', '2030-01-01', 'none')", day)
  refuse("INSERT INTO core_daily_health (observation_id, local_date) VALUES (99, '2030-01-01')")
  refuse("INSERT INTO core_running_activities (observation_id) VALUES (%d)", day)
  refuse(
    "INSERT INTO core_observations (domain, source_id, identity_key)
    VALUES ('activity', 1, 'id:5')"
  )
  for (key in c("unresolved:x", "id:", "x")) {
    refuse("INSERT INTO core_observations (domain, source_id, identity_key)
    VALUES ('activity', 1, '%s')",
      key
    )
  }
  refuse(
    "INSERT INTO core_observations (domain, source_id, identity_key)
    VALUES ('other', 1, 'id:6')"
  )
  refuse("UPDATE core_observations SET current_version_id = 2 WHERE domain = 'activity'")
  refuse("INSERT INTO core_observation_lineage VALUES (1, 99)")
  refuse("INSERT INTO core_measurement_status
    VALUES (1, 'daily_health.steps', 'daily_health', 'absent', 'x', NULL)")
  refuse("INSERT INTO core_measurement_status
    VALUES (1, 'daily_health.steps', 'activity', 'absent', 'x', NULL)")
  refuse("INSERT INTO core_measurement_status
    VALUES (1, 'activity.distance', 'activity', 'other', 'x', NULL)")
  for (change in c(
    "duration_s = -1", "avg_hr_bpm = 0", "distance_m = 'x'", "start_utc = '2030-01-01'",
    "start_local = 'x'", "local_date = '2030-01-02'", "zone_basis = 'guess'", "is_manual = 2",
    "utc_offset_s = 90000", "activity_type = NULL"
  )) refuse("UPDATE core_activities SET %s", change)
  for (change in c("steps = -1", "steps = 1.5", "local_date = 'garbage'", "resting_hr_bpm = 0")) {
    refuse("UPDATE core_daily_health SET %s", change)
  }
  refuse("UPDATE core_observation_versions SET cause = 'other'")
  refuse("UPDATE core_observation_versions SET snapshot = 'x'")
  # A source revision that was used cannot disappear.
  refuse("DELETE FROM raw_records")
})

test_that("frequent canonical queries use an index", {
  store <- local_store()
  expect_plan <- function(query, index) {
    plan <- paste(sql(store, "EXPLAIN QUERY PLAN %s", query)$detail, collapse = " | ")
    expect_match(plan, index)
  }
  year <- "local_date BETWEEN '2030-01-01' AND '2030-12-31'"
  expect_plan(paste("SELECT * FROM core_activities WHERE", year), "core_activities_date")
  expect_plan(
    "SELECT * FROM core_activities WHERE activity_type = 'running'
     ORDER BY local_date DESC LIMIT 20",
    "core_activities_type_date"
  )
  expect_plan(paste("SELECT * FROM core_daily_health WHERE", year), "core_daily_health_date")
  expect_plan("SELECT * FROM core_running_activities WHERE observation_id = 1", "PRIMARY KEY")
  expect_plan(
    "SELECT * FROM core_observations WHERE source_id=1 AND domain='x' AND identity_key='y'",
    "sqlite_autoindex_core_observations_1"
  )
  expect_plan("SELECT * FROM core_observation_versions WHERE observation_id = 1", "USING INDEX")
  expect_plan(
    "SELECT * FROM core_observation_lineage WHERE raw_revision_id = 1", "core_lineage_revision"
  )
  expect_plan("SELECT * FROM core_measurement_status WHERE observation_id = 1", "PRIMARY KEY")
  expect_plan("SELECT * FROM core_measurement_status WHERE metric_key = 'x'", "core_status_metric")
})
