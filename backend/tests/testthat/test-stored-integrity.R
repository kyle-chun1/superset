# Stored records that were changed outside of Superset. SQLite's own check does not see this,
# because the file is well formed. Duet's finding F02.

new_validation <- function(store) {
  store$rules$versions$validation <- "synthetic-validation/2"
  store$rules
}
# Change the text of stored revisions and leave their hashes, as a bad disk or a hand would.
damage <- function(store, from, to, where = "1") {
  changed <- run_sql(
    store, "UPDATE raw_record_revisions SET payload = replace(payload, '%s', '%s') WHERE %s",
    from, to, where
  )
  expect_gt(changed, 0)
  expect_equal(sql(store, "PRAGMA integrity_check")[[1]], "ok")
}
history <- function(store) {
  sql(store, "SELECT revision_number AS n, change_cause AS cause, arrival, payload_sha256 AS hash
    FROM raw_record_revisions ORDER BY raw_revision_id")
}
expect_refused <- function(result) {
  expect_equal(c(result$outcome, result$reason), c("failed", "payload_damaged"))
}

test_that("F02 a changed number, text or form is never interpreted, however often it is tried", {
  changes <- list(
    number = c("5000.5", "9000.5"), text = c("running", "cycling"), form = c("{", "{ "),
    name = c('"distance"', '"distancf"')
  )
  for (change in changes) {
    store <- local_store()
    save_list(store, 1)
    damage(store, change[1], change[2])
    before <- history(store)
    for (i in 1:2) expect_refused(normalize(store))
    expect_equal(count_rows(store, "core_observations"), 0, info = change[2])
    # Neither the text nor its hash was adjusted.
    expect_equal(history(store), before)
    expect_match(sql(store, "SELECT payload FROM raw_record_revisions")$payload, change[2],
                 fixed = TRUE)
  }
})

test_that("F02 a changed hash and a missing revision are refused as well", {
  store <- local_store()
  save_list(store, 1)
  expect_type(stored_payload(store$con, 1L), "character")
  run_sql(store, "UPDATE raw_record_revisions SET payload_sha256 = '%s'", strrep("0", 64))
  expect_error(stored_payload(store$con, 1L), class = "ingest_payload_damaged")
  expect_error(stored_payload(store$con, 99L), class = "ingest_payload_damaged")
})

test_that("F02 damage leaves the last good interpretation and the other records alone", {
  store <- local_store()
  save_list(store, 1)
  save_list(store, 1, id = "6")
  normalize(store)
  before <- list(current(store), versions(store))
  damage(store, "5000.5", "9000.5", "raw_record_id = 1")
  result <- normalize(store)
  expect_equal(result$outcome, c("failed", "unchanged"))
  expect_equal(list(current(store), versions(store)), before)
  # One damaged form is enough: without it the two cannot be compared.
  save_detail(store, 2, summaryDTO.distance = "7000")
  expect_equal(normalize(store)$outcome[1], "failed")
  expect_equal(list(current(store), versions(store)), before)
})

test_that("F02 a later revision replaces a damaged one", {
  store <- local_store()
  save_list(store, 1)
  normalize(store)
  damage(store, "5000.5", "9000.5")
  save_list(store, 2, distance = "6000")
  # What the damaged one was before is not known for certain any more.
  expect_equal(history(store)$cause, c("initial", "undetermined"))
  expect_equal(normalize(store)$outcome, "changed")
  expect_equal(current(store)$distance_m, 6000)
  expect_equal(versions(store)$n, 1:2)
})

test_that("F02 the same content, read again, is saved once more and used", {
  store <- local_store()
  save_list(store, 1)
  normalize(store)
  before <- current(store)
  damage(store, "5000.5", "9000.5")
  expect_equal(save_list(store, 2)$revisions_added, 1)
  # The provider has changed nothing, and that is not claimed either.
  expect_equal(history(store)$cause, c("initial", "undetermined"))
  expect_equal(length(unique(history(store)$hash)), 1)
  expect_equal(normalize(store)$outcome, "unchanged")
  expect_equal(current(store), before)
  # Only once: the new one is intact.
  expect_equal(save_list(store, 3)$records_unchanged, 1)
  # And an intact A, A, B, A is what it always was.
  save_list(store, 4, distance = "6000")
  save_list(store, 5)
  expect_equal(history(store)$cause, c("initial", "undetermined", "provider", "provider"))
})

test_that("F02 a damaged hash makes the cause unknown as well", {
  store <- local_store()
  save_list(store, 1)
  run_sql(store, "UPDATE raw_record_revisions SET payload_sha256 = '%s'", strrep("0", 64))
  save_list(store, 2)
  expect_equal(history(store)$cause, c("initial", "undetermined"))
  expect_equal(normalize(store)$outcome, "created")
})

test_that("F02 damaged or lost samples are replaced when the same file is read again", {
  for (damage in c("UPDATE raw_sample_blocks SET content = zeroblob(length(content))",
                   "DELETE FROM raw_sample_blocks")) {
    store <- local_recording_store()
    save_file(store, "a.zip", 1)
    expect_equal(recordings(store)$outcome, "created")
    samples <- sql(store, "SELECT * FROM core_activity_samples")
    run_sql(store, damage)
    expect_equal(recordings(store)$reason, "block_damaged")
    expect_equal(save_file(store, "a.zip", 2)$status, "added")
    expect_equal(recordings(store)$outcome, "changed")
    expect_equal(sql(store, "SELECT * FROM core_activity_samples"), samples)
    causes <- sql(store, "SELECT change_cause AS c FROM raw_record_revisions
      JOIN raw_records USING (raw_record_id) WHERE operation = 'original_file'")$c
    expect_equal(causes, c("initial", "undetermined"))
    expect_equal(save_file(store, "a.zip", 3)$status, "unchanged")
  }
})

test_that("F02 new rules never fall back to a revision before the damaged one", {
  store <- local_store()
  save_list(store, 1, distance = "4000")
  save_list(store, 2)
  save_list(store, 2, id = "6")
  normalize(store)
  before <- versions(store)
  damage(store, "5000.5", "9000.5", "raw_revision_id = 2")
  # Not checked under the new rules yet, so the check meets the damage first.
  rules <- new_validation(store)
  for (i in 1:2) {
    result <- normalize(store, rules)
    expect_equal(result$outcome, c("failed", "unchanged"))
    expect_equal(result$reason, c("payload_damaged", NA))
  }
  expect_equal(versions(store), before)
  expect_equal(sql(store, "SELECT distance_m AS d FROM core_activities")$d, c(5000.5, 5000.5))
})

test_that("F02 damage in the past does not block what is current", {
  # Under new rules for validation the old source has no result. Otherwise it still has one.
  for (changed in c("validation", "normalization")) {
    store <- local_store()
    save_list(store, 1, distance = "4000")
    normalize(store)
    save_list(store, 2)
    damage(store, "4000", "9000", "raw_revision_id = 1")
    rules <- store$rules
    rules$versions[[changed]] <- "synthetic-rules/2"
    # The old source cannot show any more that the rules explain the change.
    expect_equal(normalize(store, rules)$outcome, "changed", info = changed)
    expect_equal(versions(store)$cause, c("initial", "source_revision"), info = changed)
    expect_equal(current(store)$distance_m, 5000.5, info = changed)
  }
})

test_that("F02 a change of rules after damage leaves the cause open and saves the page", {
  store <- local_store()
  save_list(store, 1)
  damage(store, "5000.5", "9000.5")
  rules <- store$rules
  rules$versions$serialization <- "synthetic-json/2"
  ingest(store, "activity_list", json_list(list_activity("5"), list_activity("6")), 2, rules)
  expect_equal(history(store)$cause, c("initial", "undetermined", "initial"))
})

test_that("F02 what the owner has deleted stays deleted, and no message has a value", {
  store <- local_store()
  save_list(store, 1, activityName = quoted("SYNTHETIC NAME"))
  damage(store, "SYNTHETIC NAME", "PRIVATE-MARKER")
  output <- capture.output(problem <- tryCatch(stored_payload(store$con, 1L), error = identity),
                           type = "message")
  expect_no_match(paste(c(output, unlist(problem)), collapse = " "), "PRIVATE|SYNTHETIC NAME")
  suppress(store, "activity", "id:5")
  expect_equal(save_list(store, 2)$records_suppressed, 1)
  expect_equal(nrow(history(store)), 1)
  expect_refused(normalize(store))
  expect_equal(count_rows(store, "core_observations"), 0)
})

test_that("a revision that was saved in between under other rules is not used unchecked", {
  store <- local_store()
  save_list(store, 1)
  inputs <- data.frame(
    operation = "activity_list", raw_revision_id = 1L, raw_validation_id = NA_integer_
  )
  expect_error(read_sources(store$con, inputs), class = "ingest_stale_input")
})
