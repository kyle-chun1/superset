# Recordings in the database, from synthetic original files.

forbidden <- "PRIVATE|MARKER|512345678|305419896|1234567890|position|a[.]fit|[.]zip"
revisions <- function(store) {
  sql(store, "SELECT raw_revision_id AS id, revision_number AS n, change_cause AS cause, arrival
    FROM raw_record_revisions JOIN raw_records USING (raw_record_id)
    WHERE operation = 'original_file' ORDER BY 1")
}
canonical <- function(store) {
  lapply(c("recordings", "samples", "laps"), function(name) {
    sql(store, "SELECT * FROM core_activity_%s ORDER BY 1, 2", name)
  })
}

test_that("a file becomes blocks, samples and laps of the existing activity", {
  store <- local_recording_store()
  before <- current(store)
  saved <- save_file(store, "a.zip", 1)
  expect_equal(saved$status, "added")
  done <- recordings(store)
  expect_equal(done$outcome, "created")

  expect_equal(current(store), before)
  expect_equal(count_rows(store, "core_observations"), 1)
  about <- as.list(sql(store, "SELECT c.*, p.privacy_policy, p.dictionary, p.normalization
    FROM core_activity_recordings c JOIN meta_pipeline_versions p USING (pipeline_version_id)"))
  expect_equal(about$raw_revision_id, saved$revision_id)
  expect_equal(about$time_base_utc, "2030-01-05T00:00:00Z")
  expect_equal(c(about$sample_count, about$lap_count, about$time_resolution_ms), c(6, 2, 1000))
  expect_equal(about$parser_version, RECORDING_DECODER)
  expect_equal(about$fit_profile, "21.186")
  expect_equal(
    c(about$privacy_policy, about$dictionary, about$normalization),
    c("fit/1", "fit/1", "fit-normalization/1")
  )
  # In the order of the file, with the repeated and the backward time.
  expect_equal(
    sql(store, "SELECT offset_ms, hr_bpm FROM core_activity_samples ORDER BY sample_sequence"),
    data.frame(offset_ms = c(0, 1000, 1000, 3000, 2000, NA), hr_bpm = c(120, NA, NA, 254, 124, NA))
  )
  expect_equal(
    sql(store, "SELECT start_offset_ms, elapsed_s, lap_trigger FROM core_activity_laps"),
    data.frame(start_offset_ms = c(0, 2000), elapsed_s = c(2.5, 2), lap_trigger = c("manual", NA))
  )
  batch <- sql(store, "SELECT * FROM meta_ingestion_batches WHERE batch_id = %d", saved$batch_id)
  expect_equal(c(batch$records_received, batch$revisions_added), c(1, 1))
  expect_gt(batch$unlisted_fields, 0)
  expect_equal(recordings(store)$outcome, "unchanged")
  expect_sound_recordings(store)
})

test_that("A, A, B, A gives three revisions, and each can be rebuilt", {
  store <- local_recording_store()
  kept <- list()
  for (i in 1:4) {
    saved <- save_file(store, c("a.zip", "a.zip", "b.zip", "a.zip")[i], i)
    expect_equal(saved$status, c("added", "unchanged", "added", "added")[i])
    recordings(store)
    kept[[as.character(saved$revision_id)]] <- canonical(store)[2:3]
    expect_sound_recordings(store)
  }
  history <- revisions(store)
  expect_equal(history$n, 1:3)
  expect_equal(history$cause, c("initial", "provider", "provider"))
  expect_equal(count_rows(store, "raw_sample_blocks"), 9)
  expect_equal(
    sql(store, "SELECT raw_revision_id AS id FROM core_activity_recordings")$id, history$id[3]
  )
  # From the blocks of any revision to the samples and laps of its time.
  rebuilt <- function(id) {
    interpret_recording(read_blocks(store$con, id), fit_rules()$dictionary)
  }
  for (id in history$id) {
    result <- rebuilt(id)
    then <- kept[[as.character(id)]]
    for (part in 1:2) {
      columns <- result[[c("samples", "laps")[part]]]
      expect_equal(as.list(then[[part]])[names(columns)], columns)
    }
  }
  expect_equal(rebuilt(history$id[2])$samples$hr_bpm[1], 125)
  expect_equal(rebuilt(history$id[3]), rebuilt(history$id[1]))
})

test_that("a file read earlier but saved later is history only", {
  store <- local_recording_store()
  save_file(store, "b.zip", 5)
  recordings(store)
  before <- canonical(store)
  save_file(store, "a.zip", 2)
  expect_equal(revisions(store)$arrival, c("in_order", "late"))
  expect_equal(recordings(store)$outcome, "unchanged")
  expect_equal(canonical(store), before)
  expect_sound_recordings(store)
})

test_that("a new decoder alone makes no revision, and a change with it has no known cause", {
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  newer <- fit_rules()
  newer$versions$validation <- "superset-decoder/1, fit-file-parser 7.2.0, fields 21.200"
  upgrade <- function(decoded) {
    decoded$report$recording$field_table <- "21.200"
    decoded
  }
  expect_equal(save_file(store, "a.zip", 2, rules = newer, edit = upgrade)$status, "unchanged")
  expect_equal(nrow(revisions(store)), 1)
  expect_equal(count_rows(store, "raw_validations"), 3)
  # Now both decoders have read the current revision, so this change is Garmin's.
  save_file(store, "b.zip", 3, rules = newer, edit = upgrade)
  # The old decoder has not read revision 2.
  save_file(store, "a.zip", 4)
  expect_equal(revisions(store)$cause, c("initial", "provider", "undetermined"))
  recordings(store)
  expect_sound_recordings(store)
})

test_that("new rules replace the recording from the stored blocks", {
  store <- local_recording_store()
  saved <- save_file(store, "a.zip", 1)
  recordings(store)
  before <- canonical(store)
  newer <- fit_rules()
  newer$versions$normalization <- "fit-normalization/2"
  expect_equal(recordings(store, newer)$outcome, "changed")
  after <- canonical(store)
  expect_equal(after[2:3], before[2:3])
  expect_equal(after[[1]]$raw_revision_id, saved$revision_id)
  expect_false(after[[1]]$pipeline_version_id == before[[1]]$pipeline_version_id)
  expect_equal(nrow(revisions(store)), 1)
  expect_sound_recordings(store)
})

test_that("a file that cannot be used changes nothing and has a fixed reason", {
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  recordings(store)
  before <- canonical(store)
  reasons <- c(
    two_sessions.zip = "several_sessions", two_recordings.zip = "several_recordings",
    mixed_clocks.zip = "mixed_clocks", empty.zip = "empty_recording",
    settings.zip = "not_an_activity", truncated.zip = "fit_truncated",
    traversal.zip = "unsafe_path", heavy.zip = "memory_limit"
  )
  for (name in names(reasons)) {
    saved <- save_file(store, name, 2)
    expect_equal(saved$status, "refused")
    expect_equal(saved$reason, reasons[[name]])
  }
  expect_equal(nrow(revisions(store)), 1)
  recordings(store)
  expect_equal(canonical(store), before)
  expect_sound_recordings(store)
})

test_that("parts that are not supported are left out by name", {
  store <- local_recording_store()
  save_file(store, "other_parts.zip", 1)
  found <- sql(store, "SELECT field_path AS path FROM raw_validation_issues
    WHERE issue_code = 'unsupported' ORDER BY 1")$path
  expect_equal(found, c(
    "developer_fields", "heart_rate_variability", "strength_sets", "swimming_lengths",
    "timer_events"
  ))
  expect_equal(recordings(store)$outcome, "created")
})

test_that("laps without samples are kept, and no sample is made up", {
  store <- local_recording_store()
  save_file(store, "laps_only.zip", 1)
  recordings(store)
  expect_equal(count_rows(store, "core_activity_samples"), 0)
  expect_equal(count_rows(store, "core_activity_laps"), 1)
  expect_equal(sql(store, "SELECT sample_count AS n FROM core_activity_recordings")$n, 0)
  expect_sound_recordings(store)
})

test_that("a recording waits for its activity, and never creates one", {
  store <- local_store()
  save_file(store, "a.zip", 1, id = "9007199254740993")
  expect_equal(recordings(store)$outcome, "no_activity")
  expect_equal(count_rows(store, "core_observations"), 0)
  save_recorded(store, 2, id = "9007199254740992")
  normalize(store)
  expect_equal(recordings(store)$outcome, "no_activity")
  save_recorded(store, 3, id = "9007199254740993")
  normalize(store)
  expect_equal(recordings(store)$outcome, "created")
  expect_equal(
    sql(store, "SELECT identity_key AS k FROM core_activity_recordings
      JOIN core_observations USING (observation_id)")$k, "id:9007199254740993"
  )
  expect_sound_recordings(store)
})

test_that("one batch can be normalized alone", {
  store <- local_recording_store()
  save_recorded(store, 0, id = "6")
  normalize(store)
  save_file(store, "a.zip", 1)
  second <- save_file(store, "b.zip", 1, id = "6")
  done <- normalize_recordings(store$con, fit_rules(), second$batch_id)
  expect_equal(done$identity_key, "id:6")
  expect_equal(recordings(store)$outcome, c("unchanged", "created")[c(2, 1)])
  expect_sound_recordings(store)
})

# ---- Failure, races and suppression -----------------------------------------------------

test_that("a failure at any table leaves the earlier state complete", {
  tables <- c(
    "raw_sample_blocks", "raw_validations", "core_activity_recordings", "core_activity_samples",
    "core_activity_laps"
  )
  for (table in tables) {
    store <- local_recording_store()
    save_file(store, "a.zip", 1)
    recordings(store)
    before <- canonical(store)
    # Fails at the last row of the table, after everything else has been written.
    condition <- switch(table,
      core_activity_samples = "WHEN NEW.sample_sequence = 6",
      core_activity_laps = "WHEN NEW.lap_sequence = 2",
      raw_sample_blocks = "WHEN NEW.block_kind = 'timer_events'", ""
    )
    run_sql(store, "CREATE TRIGGER fail BEFORE INSERT ON %s %s
      BEGIN SELECT RAISE(ABORT, 'PRIVATE'); END", table, condition)
    error <- tryCatch(save_file(store, "b.zip", 2), error = identity)
    if (startsWith(table, "raw")) {
      expect_s3_class(error, "ingest_error")
      expect_no_match(conditionMessage(error), "PRIVATE")
      expect_equal(nrow(revisions(store)), 1)
    }
    done <- recordings(store)
    expect_equal(done$outcome, if (startsWith(table, "raw")) "unchanged" else "failed")
    expect_equal(canonical(store), before, info = table)

    run_sql(store, "DROP TRIGGER fail")
    if (startsWith(table, "raw")) {
      running <- sql(store, "SELECT max(batch_id) AS id FROM meta_ingestion_batches")$id
      finish_batch(store$con, running, "failed", "database_failure")
      save_file(store, "b.zip", 2)
    }
    expect_equal(recordings(store)$outcome, "changed")
    expect_equal(sql(store, "SELECT hr_bpm AS x FROM core_activity_samples LIMIT 1")$x, 125)
    expect_sound_recordings(store)
  }
})

test_that("an older recording never replaces one that was saved in between", {
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  other <- open_database(store$path)
  on.exit(DBI::dbDisconnect(other))
  second <- utils::modifyList(store, list(con = other))
  real <- interpret_recording
  withr::defer(assign("interpret_recording", real, envir = globalenv()))
  calls <- 0
  assign("interpret_recording", function(...) {
    calls <<- calls + 1 # nolint: assignment_linter.
    result <- real(...)
    # The other connection saves and finishes a newer file while this one is prepared.
    if (calls == 1) {
      save_file(second, "b.zip", 2)
      recordings(second)
    }
    result
  }, envir = globalenv())
  expect_equal(recordings(store)$outcome, "unchanged")
  expect_equal(sql(store, "SELECT hr_bpm AS x FROM core_activity_samples LIMIT 1")$x, 125)
  expect_sound_recordings(store)
})

test_that("work that is always overtaken gives up and changes nothing", {
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  recordings(store)
  save_file(store, "b.zip", 2)
  before <- canonical(store)
  minute <- 2
  real <- interpret_recording
  withr::defer(assign("interpret_recording", real, envir = globalenv()))
  busy <- FALSE
  assign("interpret_recording", function(...) {
    if (!busy) {
      busy <<- TRUE # nolint: assignment_linter.
      minute <<- minute + 1 # nolint: assignment_linter.
      save_file(store, if (minute %% 2 == 1) "a.zip" else "b.zip", minute)
      busy <<- FALSE # nolint: assignment_linter.
    }
    real(...)
  }, envir = globalenv())
  done <- recordings(store)
  expect_equal(c(done$outcome, done$reason), c("failed", "stale_input"))
  expect_equal(canonical(store), before)
  expect_sound_recordings(store)
})

test_that("a suppressed activity does not come back through its file", {
  # Before the file is saved.
  store <- local_recording_store()
  suppress(store, "activity", "id:5")
  expect_equal(save_file(store, "a.zip", 1)$status, "suppressed")
  expect_equal(nrow(revisions(store)), 0)
  expect_equal(count_rows(store, "raw_sample_blocks"), 0)
  expect_equal(nrow(recordings(store)), 0)

  # Between the two steps.
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  suppress(store, "activity", "id:5")
  expect_equal(recordings(store)$outcome, "suppressed")
  expect_equal(count_rows(store, "core_activity_recordings"), 0)

  # After it was saved, nothing is added or renewed. Another activity is not affected.
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  recordings(store)
  before <- canonical(store)
  suppress(store, "activity", "id:5")
  expect_equal(save_file(store, "b.zip", 2)$status, "suppressed")
  recordings(store)
  expect_equal(canonical(store), before)
  save_recorded(store, 2, id = "55")
  normalize(store)
  expect_equal(save_file(store, "b.zip", 3, id = "55")$status, "added")
  expect_equal(recordings(store)$outcome, c("suppressed", "created"))
})

test_that("deleting an activity or a revision leaves nothing behind", {
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  save_file(store, "b.zip", 2)
  recordings(store)
  run_sql(store, "PRAGMA foreign_keys = ON")
  # The revision in use cannot disappear under its recording.
  delete_raw <- function() {
    tamper(store, "DELETE FROM raw_records WHERE operation = 'original_file'")
  }
  expect_error(delete_raw(), "FOREIGN KEY")
  run_sql(store, "DELETE FROM core_activity_recordings")
  expect_equal(count_rows(store, "core_activity_samples"), 0)
  expect_equal(count_rows(store, "core_activity_laps"), 0)
  delete_raw()
  expect_equal(count_rows(store, "raw_sample_blocks"), 0)
  expect_equal(nrow(sql(store, "PRAGMA foreign_key_check")), 0)
})

# ---- Privacy and integrity ----------------------------------------------------------------

test_that("nothing outside the list reaches the database, its journal or a message", {
  store <- local_recording_store()
  shown <- capture.output(
    {
      save_file(store, "a.zip", 1)
      save_file(store, "private.zip", 2)
      print(save_file(store, "traversal.zip", 3))
      print(recordings(store))
    }, type = "output"
  )
  expect_no_match(shown, "PRIVATE|512345678|305419896")
  blocks <- DBI::dbGetQuery(store$con, "SELECT content FROM raw_sample_blocks")$content
  expect_length(blocks, 6)
  for (content in blocks) expect_no_match(block_content(content), forbidden)
  for (table in DBI::dbListTables(store$con)) {
    for (column in DBI::dbGetQuery(store$con, sprintf("SELECT * FROM %s", table))) {
      if (is.character(column)) expect_no_match(column, forbidden, info = table)
    }
  }
  files <- list.files(dirname(store$path), full.names = TRUE)
  expect_gt(length(files), 0)
  secrets <- list(
    charToRaw("PRIVATE-MARKER"), charToRaw(".FIT"), as.raw(c(0x4e, 0xb5, 0x89, 0x1e)),
    as.raw(c(0x1e, 0x89, 0xb5, 0x4e))
  )
  # Neither the file nor its hash.
  for (name in c("a.zip", "private.zip")) {
    original <- readBin(recording_files(name), "raw", 1e6)
    secrets <- c(secrets, list(
      original[1:40], charToRaw(paste0(openssl::sha256(original))),
      unclass(openssl::sha256(original))[1:32]
    ))
  }
  for (file in files) {
    bytes <- readBin(file, "raw", file.size(file))
    for (secret in secrets) expect_length(grepRaw(secret, bytes, fixed = TRUE), 0)
  }
  expect_length(workspaces_in(tempdir()), 0)
})

test_that("damage in the database is noticed and the current recording stays", {
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  recordings(store)
  before <- canonical(store)
  saved <- save_file(store, "b.zip", 2)
  other <- DBI::dbGetQuery(
    store$con, "SELECT * FROM raw_sample_blocks
                WHERE raw_revision_id <> ? AND block_kind = 'samples'",
    params = list(saved$revision_id)
  )
  # A sound block that belongs to another revision.
  unprotected(store, DBI::dbExecute(
    store$con, "UPDATE raw_sample_blocks SET content = ?, content_sha256 = ?, uncompressed_bytes = ?
      WHERE raw_revision_id = ? AND block_kind = 'samples'",
    params = list(other$content, other$content_sha256, other$uncompressed_bytes, saved$revision_id)
  ))
  done <- recordings(store)
  expect_equal(c(done$outcome, done$reason), c("failed", "block_damaged"))
  tamper(store, "DELETE FROM raw_sample_blocks WHERE raw_revision_id = %d
    AND block_kind = 'timer_events'", saved$revision_id)
  expect_equal(recordings(store)$reason, "block_damaged")
  expect_equal(canonical(store), before)
})

test_that("damage in one recording does not stop the others", {
  good <- local_recording_store()
  save_file(good, "a.zip", 1)
  payload <- sql(good, "SELECT payload FROM raw_record_revisions
    JOIN raw_records USING (raw_record_id) WHERE operation = 'original_file'")$payload
  forged <- c(
    '{"blocks":5}', '{"blocks":{"samples":5}}', '"x"', "5", "[]",
    sub('"rows":6', '"rows":"6"', payload),
    sub('"unsupported":[^]]*]', '"unsupported":["PRIVATE"]', payload)
  )
  # The last one is sound in itself, but its hash is of another payload.
  for (text in c(forged, payload)) {
    store <- local_recording_store()
    save_recorded(store, 0, id = "6")
    normalize(store)
    bad <- save_file(store, "b.zip", 1)$revision_id
    save_file(store, "a.zip", 1, id = "6")
    hash <- if (text == payload) strrep("0", 64) else sha256_text(text)
    unprotected(store, DBI::dbExecute(
      store$con, "UPDATE raw_record_revisions SET payload = ?, payload_sha256 = ?
        WHERE raw_revision_id = ?", params = list(text, hash, bad)
    ))
    done <- recordings(store)
    expect_equal(done$outcome, c("failed", "created"), info = text)
    expect_equal(done$reason, c("block_damaged", NA), info = text)
  }
})

test_that("a change of only the unsupported parts is kept", {
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  edit <- function(decoded) {
    decoded$report$recording$unsupported <- c("timer_events", "swimming_lengths")
    decoded
  }
  expect_equal(save_file(store, "a.zip", 2, edit = edit)$status, "added")
  expect_equal(save_file(store, "a.zip", 3, edit = edit)$status, "unchanged")
  expect_equal(
    sql(store, "SELECT field_path AS path FROM raw_validation_issues
      JOIN raw_validations USING (raw_validation_id)
      WHERE issue_code = 'unsupported' AND raw_revision_id = 3 ORDER BY 1")$path,
    c("swimming_lengths", "timer_events")
  )
  expect_equal(recordings(store)$outcome, "created")
  expect_sound_recordings(store)
})

test_that("a new interpretation records its own problems and names the decoder of its blocks", {
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  recordings(store)
  problems <- function() {
    sql(store, "SELECT field_path || ' ' || issue_code AS x FROM core_activity_recordings
      JOIN raw_validations USING (raw_revision_id, pipeline_version_id)
      JOIN raw_validation_issues USING (raw_validation_id) ORDER BY 1")$x
  }
  before <- problems()
  expect_true(all(c("samples.heart_rate positive", "timer_events unsupported") %in% before))
  newer <- fit_rules()
  newer$versions$normalization <- "fit-normalization/2"
  newer$versions$validation <- "superset-decoder/1, fit-file-parser 7.2.0, fields 21.200"
  metrics <- newer$dictionary$domains$activity_samples$metrics
  newer$dictionary$domains$activity_samples$metrics <- lapply(metrics, function(metric) {
    if (metric$metric == "sample.power") metric$validation <- list("finite", "positive")
    if (metric$metric == "sample.speed") metric$validation <- list("finite", "whole")
    metric
  })
  expect_equal(recordings(store, newer)$outcome, "changed")
  expect_setequal(
    setdiff(problems(), before), c("samples.power positive", "samples.enhanced_speed whole")
  )
  used <- sql(store, "SELECT parser_version, validation, normalization
    FROM core_activity_recordings JOIN meta_pipeline_versions USING (pipeline_version_id)")
  expect_equal(used$validation, RECORDING_DECODER)
  expect_equal(used$parser_version, RECORDING_DECODER)
  expect_equal(used$normalization, "fit-normalization/2")
  expect_equal(recordings(store, newer)$outcome, "unchanged")
  expect_sound_recordings(store)
})

test_that("an earlier policy is named only if its files are still the same", {
  folder <- file.path(local_dir(), "definitions")
  dir.create(folder)
  file.copy(list.files(definitions_dir, full.names = TRUE), folder, recursive = TRUE)
  policy <- file.path(folder, "storage-policy", "fit", 1:2)
  dir.create(policy[2])
  file.copy(file.path(policy[1], "original_file.json"), policy[2])
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  recordings(store)
  newer <- load_recording_rules(folder, "fit/2")
  newer$versions$normalization <- "fit-normalization/2"
  used <- function() {
    sql(store, "SELECT privacy_policy AS policy, definitions_sha256 AS sha
      FROM core_activity_recordings JOIN meta_pipeline_versions USING (pipeline_version_id)")
  }
  before <- used()
  kept <- readLines(file.path(policy[1], "original_file.json"))
  unlink(policy[1], recursive = TRUE)
  expect_equal(recordings(store, newer)$reason, "definition_invalid")
  expect_equal(used(), before)
  dir.create(policy[1])
  writeLines(c(kept, ""), file.path(policy[1], "original_file.json"))
  expect_equal(recordings(store, newer)$reason, "definition_invalid")
  expect_equal(count_rows(store, "meta_pipeline_versions"), 2)
  # With its files back, the earlier policy is named with its own hash.
  file.copy(
    file.path(definitions_dir, "storage-policy/fit/1/original_file.json"), policy[1],
    overwrite = TRUE
  )
  expect_equal(recordings(store, newer)$outcome, "changed")
  expect_equal(used(), before)
  expect_sound_recordings(store)
})

test_that("a record deleted during the work does not stop the others", {
  store <- local_recording_store()
  save_recorded(store, 0, id = "6")
  normalize(store)
  save_file(store, "a.zip", 1)
  save_file(store, "b.zip", 1, id = "6")
  # The first recording that is saved takes the other one away, as only another program could.
  for (name in sql(store, "SELECT name FROM sqlite_schema WHERE type = 'trigger'")$name) {
    run_sql(store, "DROP TRIGGER %s", name)
  }
  DBI::dbExecute(store$con, "CREATE TRIGGER gone AFTER INSERT ON core_activity_recordings BEGIN
    DELETE FROM raw_records WHERE operation = 'original_file' AND identity_key = 'id:6'; END")
  done <- recordings(store)
  expect_equal(done$outcome, c("created", "failed"))
  expect_equal(done$reason, c(NA, "stale_input"))
})

test_that("the rules in use are named exactly", {
  about <- jsonlite::fromJSON(file.path(decoder_root, "package.json"))
  expect_match(RECORDING_DECODER, about$dependencies[["fit-file-parser"]], fixed = TRUE)
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  # The same version names with other definitions are refused.
  changed <- fit_rules()
  changed$sha256 <- strrep("0", 64)
  expect_error(save_file(store, "b.zip", 2, rules = changed), class = "ingest_error")
})

test_that("reading one activity uses its key and nothing is scanned", {
  store <- local_recording_store()
  plan <- function(query) paste(sql(store, "EXPLAIN QUERY PLAN %s", query)$detail, collapse = " | ")
  reads <- c(
    "SELECT * FROM core_activity_samples WHERE observation_id = 1 ORDER BY sample_sequence",
    "SELECT * FROM core_activity_laps WHERE observation_id = 1 ORDER BY lap_sequence",
    "SELECT * FROM core_activity_recordings WHERE observation_id = 1",
    "SELECT * FROM raw_sample_blocks WHERE raw_revision_id = 1",
    "SELECT observation_id FROM core_activity_recordings WHERE raw_revision_id = 1"
  )
  for (query in reads) {
    expect_match(plan(query), "SEARCH")
    expect_no_match(plan(query), "SCAN|TEMP B-TREE")
  }
})

test_that("one activity goes through its whole life", {
  store <- local_recording_store()
  save_recorded_detail(store, 1)
  normalize(store)
  activity <- current(store)
  expect_equal(save_file(store, "a.zip", 2)$status, "added")
  expect_equal(recordings(store)$outcome, "created")
  expect_equal(save_file(store, "two_sessions.zip", 3)$status, "refused")
  expect_equal(save_file(store, "b.zip", 4)$status, "added")
  # The list changes too. The recording and the activity stay apart.
  save_recorded(store, 5, duration = "1600.5")
  save_recorded_detail(store, 5, summaryDTO.duration = "1600.5")
  normalize(store)
  expect_equal(recordings(store)$outcome, "changed")
  expect_equal(current(store)$observation_id, activity$observation_id)
  expect_equal(current(store)$duration_s, 1600.5)
  expect_equal(current(store)$start_utc, activity$start_utc)
  expect_equal(sql(store, "SELECT hr_bpm AS x FROM core_activity_samples LIMIT 1")$x, 125)
  expect_equal(sql(store, "SELECT count(DISTINCT operation) AS n FROM raw_records")$n, 3)
  # Everything can be made again from the raw layer.
  before <- canonical(store)[2:3]
  run_sql(store, "DELETE FROM core_activity_recordings")
  expect_equal(recordings(store)$outcome, "created")
  expect_equal(canonical(store)[2:3], before)
  expect_sound_recordings(store)

  suppress(store, "activity", "id:5")
  for (name in c("a.zip", "b.zip")) expect_equal(save_file(store, name, 6)$status, "suppressed")
  expect_equal(recordings(store)$outcome, "suppressed")
  expect_equal(nrow(revisions(store)), 2)
})
