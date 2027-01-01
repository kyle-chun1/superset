# Permanent deletion: what it covers, what it leaves, and what stops it.

two_activities <- function(env = parent.frame()) {
  store <- local_vault(env)
  save_recorded(store, 0, activityName = quoted("DELETEDMARK"))
  save_recorded_detail(store, 1, activityName = quoted("DELETEDMARK"), description = quoted(
    "DELETEDMARK two"
  ))
  save_list(store, 2, id = "6", activityName = quoted("KEPTMARK"))
  save_file(store, "ordinary.zip", 3)
  normalize(store)
  recordings(store)
  store
}

test_that("every table that refers to an observation or a record is in the deletion", {
  store <- local_store()
  # A view holds nothing itself.
  tables <- sql(store, "SELECT name FROM sqlite_schema WHERE type = 'table'")$name
  refers <- function(column) {
    Filter(function(table) {
      column %in% sql(store, "SELECT name FROM pragma_table_info('%s')", table)$name
    }, tables)
  }
  expect_setequal(
    union(refers("observation_id"), refers("observation_version_id")), names(OBSERVATION_TABLES)
  )
  # Issues belong to a validation. Checks of recordings belong to both sides.
  expect_setequal(
    c(union(refers("raw_record_id"), refers("raw_revision_id")), "raw_validation_issues"),
    c(names(RECORD_TABLES), "core_observation_lineage", "core_activity_recordings",
      "core_measurement_status")
  )
  # Whatever holds the key of an observation in another way.
  expect_setequal(refers("identity_key"), c(
    "raw_records", "core_observations", "sync_work", "meta_deletion_suppressions"
  ))
})

test_that("nothing of a deleted activity is left, and nothing of another one is touched", {
  store <- two_activities()
  before <- count_rows(store, "core_activity_samples")
  expect_gt(before, 0)
  kept <- sql(store, "SELECT * FROM core_activities a JOIN core_observations USING (observation_id)
                      WHERE identity_key = 'id:6'")
  preview <- preview_deletion(store$con, deletion_items("activity id:5"))
  expect_equal(preview$counts$samples, before)
  expect_equal(preview$counts$recordings, 1)
  expect_equal(preview$counts$records, 3)
  expect_true(length(left_in_files(store, "DELETEDMARK")) > 0)
  result <- delete_now(store, deletion_items("activity id:5"))
  expect_equal(result$cleanup, "complete")
  expect_length(left_in_files(store, "DELETEDMARK"), 0)
  expect_true(length(left_in_files(store, "KEPTMARK")) > 0)
  for (table in c("core_activity_samples", "core_activity_laps", "core_activity_recordings",
                  "core_recording_checks", "raw_sample_blocks")) {
    expect_equal(count_rows(store, table), 0, info = table)
  }
  expect_equal(sql(
    store, "SELECT * FROM core_activities a JOIN core_observations USING (observation_id)
            WHERE identity_key = 'id:6'"
  ), kept)
  expect_sound_recordings(store, deleted = TRUE)
  # What stays is the least that is needed: a key and random numbers.
  expect_equal(sql(store, "SELECT domain, identity_key FROM meta_deletion_suppressions"),
               data.frame(domain = "activity", identity_key = "id:5"))
  # And it does not come back.
  save_list(store, 5, id = "5", activityName = quoted("DELETEDMARK"))
  expect_equal(save_file(store, "ordinary.zip", 6)$status, "suppressed")
  expect_equal(count_rows(store, "raw_sample_blocks"), 0)
  normalize(store)
  expect_length(left_in_files(store, "DELETEDMARK"), 0)
})

test_that("a contradictory record that only names the activity goes with it", {
  store <- local_vault()
  save_list(store, 0, id = "5")
  ingest(store, "activity_list", json_list(
    list_activity("5", activityName = quoted("DELETEDMARK one")),
    list_activity("5", activityName = quoted("DELETEDMARK two"))
  ), 1)
  normalize(store)
  expect_gt(sql(store, "SELECT count(*) AS n FROM raw_records
                        WHERE identity_key LIKE 'unresolved:%%'")$n, 0)
  delete_now(store, deletion_items("activity id:5"))
  expect_equal(count_rows(store, "raw_records"), 0)
  expect_length(left_in_files(store, "DELETEDMARK"), 0)
})

test_that("other kinds of observations can be deleted too", {
  store <- local_vault()
  ingest(store, "daily_summary", daily_page(
    daily_day("2030-01-01", movement.steps.value = "7777"), daily_day("2030-01-02")
  ))
  normalize(store)
  delete_now(store, deletion_items("daily_health date:2030-01-01"))
  expect_equal(sql(store, "SELECT identity_key FROM core_observations")$identity_key,
               "date:2030-01-02")
  expect_equal(sql(store, "SELECT identity_key FROM raw_records")$identity_key, "date:2030-01-02")
})

test_that("a confirmation fits one scope in one state only", {
  store <- two_activities()
  code <- function(...) preview_deletion(store$con, deletion_items(...))$confirmation
  attempt <- function(items, code) {
    delete_items(store$con, store$config, store$backup, repo_root, store$rules, items, code)
  }
  five <- code("activity id:5")
  expect_match(five, "^[0-9a-f]{12}$")
  for (wrong in list("", "yes", code("activity id:6"), code("activity id:5", "activity id:6"),
                     substr(five, 1, 11), NULL, NA_character_)) {
    expect_error(attempt(deletion_items("activity id:5"), wrong), class = "maintenance_error")
  }
  # New data since the preview.
  save_recorded(store, 9, distance = "1")
  expect_maintenance_error(
    "confirmation_differs", attempt(deletion_items("activity id:5"), five)
  )
  expect_equal(count_rows(store, "meta_deletions"), 0)
  expect_equal(count_rows(store, "raw_records"), 4)
  # A key that does not exist is a mistake, and nothing else is deleted either.
  expect_maintenance_error("nothing_selected", code("activity id:5", "activity id:77"))
})

test_that("without the backup disk nothing is deleted, and nothing is noted", {
  store <- two_activities()
  items <- deletion_items("activity id:5")
  code <- preview_deletion(store$con, items)$confirmation
  attempt <- function() {
    delete_items(store$con, store$config, store$backup, repo_root, store$rules, items, code)
  }
  moved <- paste0(store$backup$dir, "-away")
  file.rename(store$backup$dir, moved)
  expect_maintenance_error("destination_missing", attempt())
  # An empty folder with the same name is not the disk.
  dir.create(store$backup$dir)
  expect_maintenance_error("destination_missing", attempt())
  unlink(store$backup$dir, recursive = TRUE)
  file.rename(moved, store$backup$dir)
  local({
    local_constant("free_bytes", function(...) 1000)
    expect_maintenance_error("space_low", attempt())
  })
  expect_equal(count_rows(store, "meta_deletions"), 0)
  expect_equal(count_rows(store, "raw_records"), 4)
})

test_that("a deletion whose ledger cannot be saved stays open and blocks everything else", {
  store <- two_activities()
  items <- deletion_items("activity id:5")
  code <- preview_deletion(store$con, items)$confirmation
  real <- encrypt_stream
  calls <- 0
  local({
    # The first ledger is written before anything is noted, the second belongs to the deletion.
    local_constant("encrypt_stream", function(...) {
      calls <<- calls + 1 # nolint: assignment_linter.
      if (calls > 1) maintenance_abort("encryption_failed")
      real(...)
    })
    expect_maintenance_error("encryption_failed", delete_items(
      store$con, store$config, store$backup, repo_root, store$rules, items, code
    ))
  })
  expect_equal(nrow(open_deletions(store$con)), 1)
  # Nothing is deleted before the directive is safe outside.
  expect_equal(count_rows(store, "raw_records"), 4)
  expect_maintenance_error("privacy_pending", back_up(store))
  expect_maintenance_error("privacy_pending", delete_now(store, deletion_items("activity id:6")))
  result <- with_coordinator(store$path, sync_settings(), "incremental", function(sync) NULL,
                             source_root = repo_root)
  expect_equal(result$reason, "privacy_pending")
  expect_equal(resume_now(store)$finished, 1)
  expect_equal(nrow(open_deletions(store$con)), 0)
  expect_equal(sql(store, "SELECT identity_key FROM raw_records")$identity_key, "id:6")
  expect_length(left_in_files(store, "DELETEDMARK"), 0)
  back_up(store)
})

test_that("results that depend on an observation are told before it goes", {
  store <- two_activities()
  told <- NULL
  local_constant("DERIVED_RESULTS", list(function(con, observations) {
    told <<- c(told, observations) # nolint: assignment_linter.
  }))
  id <- sql(store, "SELECT observation_id AS id FROM core_observations
                    WHERE identity_key = 'id:5'")$id
  delete_now(store, deletion_items("activity id:5"))
  expect_equal(told, id)
})

test_that("a list of the owner is private and exact", {
  file <- tempfile()
  on.exit(unlink(file))
  read <- function(lines, mode = "600") {
    writeLines(lines, file)
    Sys.chmod(file, mode)
    read_deletion_list(file, repo_root)
  }
  expect_equal(read(c("activity id:5", "", "activity  id:5", "sleep date:2030-01-01"))$identity_key,
               c("id:5", "id:5", "date:2030-01-01"))
  expect_maintenance_error("identity_unsafe", read("activity id:5", "644"))
  for (bad in c("", "activity", "activity 5", "activity id:5 6", "other id:5", "activity id:%",
                "activity unresolved:x")) {
    expect_maintenance_error("nothing_selected", read(bad))
  }
})
