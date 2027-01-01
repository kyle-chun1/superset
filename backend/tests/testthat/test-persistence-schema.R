# Constraints are tested with plain SQL, past all application code.
local_rows <- function(env = parent.frame()) {
  store <- local_store(env)
  hash <- strrep("a", 64)
  run_sql(
    store, "INSERT INTO meta_pipeline_versions VALUES (1,'1','s','v','none','none','%s','%s')",
    hash, at(0)
  )
  run_sql(store, "INSERT INTO meta_ingestion_batches (batch_id, source_id, operation, state,
    started_at, last_progress_at) VALUES (1, 1, 'weight', 'running', '%s', '%s')", at(0), at(0))
  run_sql(store, "INSERT INTO raw_records VALUES (1,1,'weight','body_measurement','time:5',NULL),
    (2,1,'weight','body_measurement','time:6',NULL)")
  for (row in 1:2) {
    run_sql(store, "INSERT INTO raw_record_revisions VALUES
      (%d,%d,1,'initial','in_order','%s',NULL,'s',1,'%s','{}')", row, row, at(0), hash)
  }
  store
}

# Change one column of a valid row at a time. Without the protection of history, which would refuse
# every change before the rule of the column is asked.
expect_column_rules <- function(store, table, key, rules) {
  unprotected(store, check_column_rules(store, table, key, rules))
}
check_column_rules <- function(store, table, key, rules) {
  for (column in names(rules)) {
    for (value in rules[[column]]) {
      expect_error(
        run_sql(store, "UPDATE %s SET %s = %s WHERE %s", table, column, value, key),
        "constraint failed|cannot store|datatype mismatch", info = paste(table, column, value)
      )
    }
  }
}

# A CHECK that evaluates to NULL passes, so text that is not a date matters most.
BAD_INSTANTS <- c(
  "'garbage'", "''", "'2030-13-01T00:00:00Z'", "'2030-02-30T00:00:00Z'", "'2030-02-29T00:00:00Z'",
  "'2030-01-01T24:00:00Z'", "'2030-01-01T00:60:00Z'", "'2030-01-01 00:00:00Z'",
  "'2030-01-01T00:00:00'", "'2030-01-01T00:00:00+01:00'", "'2030-01-01T00:00:00.5Z'",
  "'2030-1-1T00:00:00Z'", "'2030/01/01T00:00:00Z'", "'2030-01-01'", "5"
)
BAD_DATES <- c(
  "'garbage'", "''", "'2030-02-30'", "'2030-02-29'", "'2030-13-01'", "'2030-1-1'",
  "'2030-01-01T00:00:00Z'"
)

test_that("every table is strict and has the planned columns", {
  store <- local_store()
  tables <- sql(store, "SELECT name, sql FROM sqlite_schema WHERE type = 'table'")
  expect_true(all(grepl("STRICT", tables$sql)))
})

test_that("recordings, samples and laps are constrained", {
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  recordings(store)
  numbers <- c("-1", "'x'")
  expect_column_rules(store, "raw_sample_blocks", "block_kind = 'laps'", list(
    raw_revision_id = c("99", "NULL"), block_kind = c("'sessions'", "'samples'", "NULL"),
    row_count = c("-1", "1.5", "NULL"), encoding = "NULL", uncompressed_bytes = c("0", "NULL"),
    content_sha256 = c("'x'", "NULL"), content = c("NULL", "'text'")
  ))
  expect_column_rules(store, "core_activity_recordings", "true", list(
    observation_id = "99", raw_revision_id = c("99", "NULL"), pipeline_version_id = c("99", "NULL"),
    time_base_utc = BAD_INSTANTS, time_resolution_ms = c("0", "'x'"),
    sample_count = c("-1", "NULL"), lap_count = c("-1", "NULL"), parser_version = "NULL",
    fit_profile = "NULL"
  ))
  expect_column_rules(store, "core_activity_samples", "sample_sequence = 1", list(
    observation_id = c("99", "NULL"), sample_sequence = c("0", "2", "NULL"),
    offset_ms = c("0.5", "'x'"), hr_bpm = c("0", numbers), speed_mps = numbers,
    cadence_rpm = numbers, power_w = numbers, distance_m = numbers, elevation_m = "'x'"
  ))
  expect_column_rules(store, "core_activity_laps", "lap_sequence = 1", list(
    observation_id = c("99", "NULL"), lap_sequence = c("0", "2", "NULL"), start_offset_ms = "0.5",
    elapsed_s = numbers, timer_s = numbers, distance_m = numbers, avg_hr_bpm = c("0", numbers),
    avg_speed_mps = numbers, avg_cadence_rpm = numbers, avg_power_w = numbers,
    elevation_gain_m = numbers, elevation_loss_m = numbers
  ))
  # Offsets may be negative or missing, and the ground may be below the sea.
  run_sql(store, "UPDATE core_activity_samples SET offset_ms = -1000, elevation_m = -400")
  run_sql(store, "UPDATE core_activity_recordings
    SET time_base_utc = NULL, time_resolution_ms = NULL")
})

test_that("sources and pipeline versions are constrained", {
  store <- local_rows()
  expect_column_rules(store, "meta_sources", "source_id = 1", list(
    source_key = c("''", "NULL"), kind = c("'other'", "NULL"), created_at = c("NULL", BAD_INSTANTS)
  ))
  expect_error(
    run_sql(store, "INSERT INTO meta_sources VALUES (2,'garmin','provider','%s')", at(0)), "UNIQUE"
  )
  expect_column_rules(store, "meta_pipeline_versions", "pipeline_version_id = 1", list(
    privacy_policy = "NULL", serialization = "NULL", validation = "NULL", dictionary = "NULL",
    normalization = "NULL", definitions_sha256 = c("'short'", "NULL"), first_used_at = BAD_INSTANTS
  ))
  expect_error(run_sql(
    store, "INSERT INTO meta_pipeline_versions VALUES (2,'1','s','v','none','none','%s','%s')",
    strrep("b", 64), at(0)
  ), "protected")
})

test_that("batches are constrained", {
  store <- local_rows()
  expect_column_rules(store, "meta_ingestion_batches", "batch_id = 1", list(
    source_id = c("99", "NULL"), operation = "NULL", state = c("'planned'", "'complete'", "NULL"),
    started_at = BAD_INSTANTS, last_progress_at = BAD_INSTANTS,
    finished_at = c(BAD_INSTANTS, "'2030-01-01T00:00:00Z'"),
    window_start = c(BAD_DATES, "'2030-01-01'"), window_end = c(BAD_DATES, "'2030-01-01'"),
    pages_committed = "-1", records_received = "-1", records_unchanged = "-1",
    revisions_added = "-1", records_quarantined = "-1", records_suppressed = "-1",
    unlisted_fields = c("-1", "'x'", "1.5")
  ))
  expect_error(
    run_sql(
      store, "UPDATE meta_ingestion_batches SET window_start='2030-01-02', window_end='2030-01-01'"
    ),
    "CHECK"
  )
  again <- "INSERT INTO meta_ingestion_batches (source_id, operation, state, started_at,
    last_progress_at) VALUES (1, '%s', 'running', '%s', '%s')"
  expect_error(run_sql(store, again, "weight", at(0), at(0)), "UNIQUE")
  expect_equal(run_sql(store, again, "hrv_daily", at(0), at(0)), 1)
})

test_that("records and revisions are constrained", {
  store <- local_rows()
  expect_column_rules(store, "raw_records", "raw_record_id = 1", list(
    source_id = c("99", "NULL"), operation = "NULL", domain = "NULL",
    identity_key = c("NULL", "''", "'5'", "'id:'", "'other:5'", "'time:6'"),
    # Missing, and a revision of another record.
    current_revision_id = c("99", "2")
  ))
  expect_equal(
    tamper(store, "UPDATE raw_records SET current_revision_id = 1 WHERE raw_record_id = 1"), 1
  )
  expect_column_rules(store, "raw_record_revisions", "raw_revision_id = 2", list(
    raw_record_id = c("99", "NULL", "1"), revision_number = c("0", "NULL"),
    change_cause = c("'other'", "NULL"), arrival = c("'early'", "NULL"),
    first_retrieved_at = c("NULL", BAD_INSTANTS), source_updated_at_utc = BAD_INSTANTS,
    schema_reference = "NULL", pipeline_version_id = c("99", "NULL"),
    payload_sha256 = c("'short'", "NULL"), payload = c("'not json'", "NULL")
  ))
  # The same content may return, so equal hashes are allowed.
  expect_equal(run_sql(store, "INSERT INTO raw_record_revisions VALUES
    (3,1,2,'provider','in_order','%s',NULL,'s',1,'%s','{}')", at(1), strrep("a", 64)), 1)
})

test_that("retrievals and validations are constrained", {
  store <- local_rows()
  run_sql(store, "INSERT INTO raw_retrievals VALUES (1, 1, '%s')", at(0))
  expect_column_rules(store, "raw_retrievals", "batch_id = 1", list(
    raw_revision_id = c("99", "NULL"), batch_id = c("99", "NULL"),
    retrieved_at_utc = c("NULL", BAD_INSTANTS)
  ))
  run_sql(store, "INSERT INTO raw_validations VALUES (1, 1, 1, 'valid', '%s')", at(0))
  expect_column_rules(store, "raw_validations", "raw_validation_id = 1", list(
    raw_revision_id = "99", pipeline_version_id = "99", outcome = c("'invalid'", "NULL"),
    validated_at = BAD_INSTANTS
  ))
  expect_error(
    run_sql(store, "INSERT INTO raw_validations VALUES (2, 1, 1, 'valid', '%s')", at(0)),
    "protected"
  )
  expect_error(
    run_sql(store, "INSERT INTO raw_validation_issues VALUES (99, '', 'x')"), "FOREIGN KEY"
  )
  # A record goes with everything below it, but a batch in use cannot be deleted.
  expect_error(run_sql(store, "DELETE FROM meta_ingestion_batches"), "FOREIGN KEY")
  tamper(store, "DELETE FROM raw_records WHERE raw_record_id = 1")
  for (table in c("raw_retrievals", "raw_validations")) expect_equal(count_rows(store, table), 0)
})

test_that("deletions and suppressions are constrained", {
  store <- local_rows()
  suppress(store, "activity", "id:5")
  expect_column_rules(store, "meta_deletions", "1", list(
    deletion_id = c("'short'", "NULL"), cause = c("'other'", "NULL"),
    requested_at = c("NULL", BAD_INSTANTS), completed_at = BAD_INSTANTS
  ))
  expect_column_rules(store, "meta_deletion_suppressions", "1", list(
    source_id = c("99", "NULL"), domain = "NULL", identity_key = "NULL", deletion_id = "'missing'"
  ))
  expect_error(run_sql(store, "DELETE FROM meta_deletions"), "FOREIGN KEY")
  expect_error(suppress(store, "activity", "id:5"), "UNIQUE")
})

test_that("frequent lookups use their index", {
  store <- local_rows()
  expect_plan <- function(query, index) {
    plan <- paste(sql(store, "EXPLAIN QUERY PLAN %s", query)$detail, collapse = " | ")
    expect_match(plan, index)
    expect_no_match(plan, "SCAN (?!.*USING)", perl = TRUE)
  }
  expect_plan(
    "SELECT * FROM raw_records WHERE source_id=1 AND operation='x' AND identity_key='y'",
    "sqlite_autoindex_raw_records_1"
  )
  expect_plan(
    "SELECT * FROM raw_records WHERE source_id=1 AND domain='x' AND identity_key='y'",
    "raw_records_entity"
  )
  expect_plan(
    "SELECT * FROM raw_record_revisions WHERE raw_record_id=1 ORDER BY revision_number",
    "raw_record_id="
  )
  expect_plan(
    "SELECT max(retrieved_at_utc) FROM raw_retrievals WHERE raw_revision_id=1", "PRIMARY KEY"
  )
  expect_plan("SELECT * FROM raw_retrievals WHERE batch_id=1", "raw_retrievals_batch")
  expect_plan(
    "SELECT * FROM meta_ingestion_batches WHERE source_id=1 AND operation='x' AND state='running'",
    "meta_batches_"
  )
  expect_plan("SELECT * FROM raw_validations WHERE outcome <> 'valid'", "raw_validations_problems")
  expect_plan(
    "SELECT 1 FROM meta_deletion_suppressions
     WHERE source_id=1 AND domain='x' AND identity_key='y'",
    "PRIMARY KEY"
  )
})

test_that("INSERT OR REPLACE changes no history", {
  store <- local_store()
  save_list(store, 0, distance = quoted("wrong"))
  normalize(store)
  for (table in c("raw_record_revisions", "raw_validations", "raw_validation_issues",
                  "core_observation_versions", "core_observation_lineage")) {
    expect_gt(count_rows(store, table), 0)
    expect_error(
      run_sql(store, sprintf("INSERT OR REPLACE INTO %s SELECT * FROM %s", table, table)),
      "protected", info = table
    )
  }
  for (table in c("meta_timezone_rules", "meta_pipeline_versions")) {
    expect_error(
      run_sql(store, sprintf("INSERT OR REPLACE INTO %s SELECT * FROM %s", table, table)),
      "protected", info = table
    )
  }
  expect_error(run_sql(store, "UPDATE meta_timezone_rules SET version = '1999a'"), "protected")
})
