# One small story through the whole path, from an empty file to a reopened database.
# Expected counts and values were worked out by hand from the specification. The end
# is checked with plain SQL on a separate connection.
test_that("synthetic records keep their meaning from the first page to a reopened file", {
  config <- test_config(local_dir())
  # 1-2. A database of M2.2 with nothing in it is upgraded to the present one.
  earlier <- local_dir()
  file.copy(read_migrations(migrations_dir)$path[1:2], earlier)
  initialize_database(config, earlier)
  expect_equal(
    initialize_database(config, migrations_dir),
    c("0003_canonical_observations", "0004_activity_recordings", "0005_synchronization",
      "0006_real_data_readiness", "0007_recovery_evidence")
  )
  con <- open_database(config$db_path)
  withr::defer(if (DBI::dbIsValid(con)) DBI::dbDisconnect(con))
  # 3. Source.
  rules <- load_rules(definitions_dir)
  store <- list(con = con, rules = rules, source_id = ensure_source(con, "garmin"))
  step <- function(operation, minute, text) {
    batch <- start_batch(con, store$source_id, operation, "2030-01-01", "2030-01-31")
    ingest_page(con, rules, batch, text, at(minute))
    finish_batch(con, batch, "complete")
    normalize_batch(con, rules, batch)$outcome
  }
  run <- '{"activityId":9007199254740993,"activityName":"SYNTHETIC run","ownerId":77,
    "startLatitude":12.345678,"startTimeLocal":"2030-01-15 06:30:00",
    "startTimeGMT":"2030-01-15 11:30:00","activityType":{"typeKey":"running","private":"LEAK"},
    "distance":10000.0,"duration":3000,"averageHR":%s,"avgStrideLength":120}'
  detail <- '{"activityId":9007199254740993,"activityTypeDTO":{"typeKey":"running"},
    "timeZoneUnitDTO":{"timeZone":"America/New_York"},
    "summaryDTO":{"startTimeLocal":"2030-01-15T06:30:00.0","startTimeGMT":"2030-01-15T11:30:00.0",
    "distance":1e4,"averageHR":%s,"strideLength":120,"startLatitude":12.345678}}'

  # 4-11. List. 12-13. Detail, the same activity. 14. The same detail again.
  expect_equal(step("activity_list", 1, sprintf("[%s]", sprintf(run, "150"))), "created")
  expect_equal(step("activity_detail", 2, sprintf(detail, "150")), "changed")
  expect_equal(step("activity_detail", 3, sprintf(detail, "150.0")), "unchanged")
  # 15-17. The detail changes and now contradicts the list.
  expect_equal(step("activity_detail", 4, sprintf(detail, "155")), "changed")
  # 18. The list follows.
  expect_equal(step("activity_list", 5, sprintf("[%s]", sprintf(run, "155"))), "changed")
  # 20-21. One day with a real zero, a null, a missing and an impossible value.
  expect_equal(step("daily_summary", 6, '{"data":[{"calendarDate":"2030-01-15","uuid":"SYNTHETIC",
    "movement":{"steps":{"value":0}},"heartRate":{"restingValue":null,"maxValue":-3},
    "stress":{"avgLevel":20}}]}'), "created")
  # 22. A deleted activity is offered again.
  suppress(store, "activity", "id:42")
  step("activity_list", 7, '[{"activityId":42,"startTimeLocal":"2030-01-16 06:30:00"}]')
  # 23. A page that fails in the middle.
  DBI::dbExecute(con, "CREATE TRIGGER stop_here BEFORE INSERT ON raw_validations
    BEGIN SELECT raise(ABORT, 'x'); END")
  batch <- start_batch(con, store$source_id, "activity_list")
  expect_error(ingest_page(con, rules, batch, sprintf("[%s]", sprintf(run, "1")), at(8)))
  DBI::dbExecute(con, "DROP TRIGGER stop_here")

  # 24. The program ends here and starts again.
  DBI::dbDisconnect(con)
  con <- open_database(config$db_path)
  store$con <- con
  expect_equal(interrupt_batches(con), 1)
  expect_equal(normalize(store)$outcome, c("unchanged", "unchanged"))

  # 19 and 25. What is in the file.
  ask <- function(query) DBI::dbGetQuery(con, query)
  counts <- c(
    meta_sources = 1, meta_pipeline_versions = 1, meta_ingestion_batches = 8, raw_records = 3,
    raw_record_revisions = 5, raw_retrievals = 6, raw_validations = 5, core_observations = 2,
    core_observation_versions = 5, core_activities = 1, core_running_activities = 1,
    core_daily_health = 1, core_measurement_status = 2, core_observation_lineage = 8
  )
  for (table in names(counts)) {
    expect_equal(ask(paste("SELECT count(*) AS n FROM", table))$n, counts[[table]], info = table)
  }
  expect_equal(
    ask("SELECT external_id, distance_m, duration_s, avg_hr_bpm, time_zone, zone_basis,
      utc_offset_s, local_date, avg_stride_length_m
      FROM core_activities JOIN core_running_activities USING (observation_id)"),
    data.frame(
      external_id = "9007199254740993", distance_m = 10000, duration_s = 3000, avg_hr_bpm = 155,
      time_zone = "America/New_York", zone_basis = "source_zone", utc_offset_s = -18000L,
      local_date = "2030-01-15", avg_stride_length_m = 1.2
    )
  )
  expect_equal(
    ask("SELECT version_number AS n,
      json_extract(snapshot, '$.values.core_activities.avg_hr_bpm') AS hr,
      json_extract(snapshot, '$.statuses.\"activity.avg_hr\".reason') AS reason,
      (SELECT count(*) FROM core_observation_lineage l
       WHERE l.observation_version_id = v.observation_version_id) AS inputs
      FROM core_observation_versions v JOIN core_observations USING (observation_id)
      WHERE domain = 'activity' ORDER BY n"),
    data.frame(
      n = 1:4, hr = c(150, 150, NA, 155), reason = c(NA, NA, "source_disagreement", NA),
      inputs = c(1L, 2L, 2L, 2L)
    )
  )
  expect_equal(
    ask("SELECT steps, resting_hr_bpm, max_hr_bpm, min_hr_bpm, stress_avg FROM core_daily_health"),
    data.frame(
      steps = 0L, resting_hr_bpm = NA_real_, max_hr_bpm = NA_real_, min_hr_bpm = NA_real_,
      stress_avg = 20
    )
  )
  expect_equal(statuses(store)$status, c("invalid", "source_null"))
  expect_equal(
    ask("SELECT state, records_suppressed AS s FROM meta_ingestion_batches
      ORDER BY batch_id DESC LIMIT 2"),
    data.frame(state = c("interrupted", "complete"), s = c(0L, 1L))
  )
  # SHA-256 of the first record, from a separate tool.
  expect_equal(
    ask("SELECT payload_sha256 AS h FROM raw_record_revisions ORDER BY raw_revision_id LIMIT 1")$h,
    "969bf17ab26505ffb2500c40965fc59a0996c2d6219967352d099d8b4fcc2bb6"
  )
  everything <- unlist(lapply(table_names(con), function(t) unlist(DBI::dbReadTable(con, t))))
  expect_length(grep("LEAK|12.345678|ownerId|startLatitude", everything), 0)
  expect_sound_canonical_layer(store)
})
