# Checks of stored data and what follows from each finding.

checked_store <- function(env = parent.frame()) {
  store <- local_vault(env)
  save_recorded(store, 0)
  save_list(store, 1, id = "6")
  save_file(store, "ordinary.zip", 2)
  normalize(store)
  recordings(store)
  back_up(store)
  store
}
content <- function(store, ...) check_content(store$con, store$rules, dir = store$backup$dir, ...)
counted <- function(result) Filter(function(n) n > 0, unlist(result$findings))

test_that("a sound database has no findings", {
  store <- checked_store()
  result <- check_everything(store$con, store$rules, store$backup$dir)
  expect_equal(result$state, "complete")
  expect_length(counted(result), 0)
  expect_null(read_suspension(store$path))
  status <- integrity_status(store$con)
  expect_false(status$quick_overdue || status$full_overdue || status$content_overdue)
  later <- integrity_status(store$con, Sys.time() + 32 * 86400)
  expect_true(later$quick_overdue && later$full_overdue && later$content_overdue)
})

test_that("each kind of damage has its own finding", {
  damage <- list(
    damaged_records = "UPDATE raw_record_revisions SET payload = '{\"activityId\":6}'
      WHERE raw_revision_id = 2",
    damaged_recordings = "UPDATE raw_sample_blocks SET content_sha256 = lower(hex(zeroblob(32)))
      WHERE block_kind = 'laps'",
    damaged_interpretations = "UPDATE core_observation_versions SET snapshot = '{}'
      WHERE observation_version_id = 1",
    wrong_revision_pointers = "UPDATE raw_records SET current_revision_id = NULL
      WHERE raw_record_id = 2",
    wrong_version_pointers = "UPDATE core_observations SET current_version_id = NULL
      WHERE observation_id = 2",
    missing_history = "UPDATE raw_record_revisions SET revision_number = 3
      WHERE raw_revision_id = 2",
    wrong_sample_counts = "DELETE FROM core_activity_samples WHERE sample_sequence = 1"
  )
  for (name in names(damage)) {
    store <- checked_store()
    tamper(store, "%s", damage[[name]])
    result <- content(store)
    expect_equal(result$state, "complete", info = name)
    expect_true(name %in% names(counted(result)), info = paste(name, names(counted(result))))
    # One bad record stops nobody else, and no hash was made to fit.
    expect_null(read_suspension(store$path))
    again <- counted(content(store))
    expect_equal(again, counted(result), info = name)
  }
})

test_that("damaged content is never read as if it were sound, and comes back from the provider", {
  store <- checked_store()
  tamper(store, "UPDATE raw_record_revisions SET payload = '{\"activityId\":6}'
                 WHERE raw_revision_id = 2")
  expect_error(stored_payload(store$con, 2), class = "ingest_payload_damaged")
  expect_false(version_intact(store$con, sql(store, "
    SELECT current_version_id AS id FROM core_observations WHERE identity_key = 'id:6'")$id))
  expect_true(version_intact(store$con, sql(store, "
    SELECT current_version_id AS id FROM core_observations WHERE identity_key = 'id:5'")$id))
})

test_that("a deleted record that is back stops all writing until it is gone", {
  store <- checked_store()
  delete_now(store, deletion_items("activity id:6"))
  run_sql(store, "INSERT INTO raw_records (source_id, operation, domain, identity_key)
                  VALUES (%d, 'activity_list', 'activity', 'id:6')", store$source_id)
  expect_equal(names(counted(content(store))), "unfulfilled_directives")
  expect_equal(read_suspension(store$path)$reason, "privacy_violated")
  expect_maintenance_error("suspended", with_maintenance(store$path, function(con) NULL))
  result <- with_coordinator(store$path, sync_settings(), "incremental", function(sync) NULL,
                             source_root = repo_root)
  expect_equal(result$reason, "suspended")
  # Reading goes on, and only a complete check lifts it.
  expect_equal(nrow(with_database(store$path, function(con) {
    DBI::dbGetQuery(con, "SELECT 1 FROM core_observations")
  })), 1)
  run_sql(store, "DELETE FROM raw_records WHERE identity_key = 'id:6'")
  content(store)
  expect_equal(read_suspension(store$path)$reason, "privacy_violated")
  check_everything(store$con, store$rules, store$backup$dir)
  expect_null(read_suspension(store$path))
})

test_that("a lost ledger stops all writing, also if the disk is not there for the next check", {
  store <- checked_store()
  file <- ledger_file(store$backup$dir, 1)
  file.rename(file, paste0(file, ".away"))
  expect_equal(names(counted(content(store))), "ledger_mismatch")
  expect_equal(read_suspension(store$path)$reason, "ledger_inconsistent")
  check_everything(store$con, store$rules, NULL)
  expect_equal(read_suspension(store$path)$reason, "ledger_inconsistent")
  file.rename(paste0(file, ".away"), file)
  check_everything(store$con, store$rules, store$backup$dir)
  expect_null(read_suspension(store$path))
})

test_that("a damaged or lost backup is found, and does not count", {
  store <- checked_store()
  name <- list_backups(store$backup$dir)$name
  file <- file.path(store$backup$dir, paste0(name, ".age"))
  bytes <- readBin(file, "raw", file.size(file))
  bytes[2000] <- xor(bytes[2000], as.raw(1))
  writeBin(bytes, file)
  expect_equal(names(counted(content(store))), "damaged_backups")
  unlink(file)
  expect_equal(names(counted(content(store))), "damaged_backups")
})

test_that("broken references stop writing, and a broken file stops everything", {
  store <- checked_store()
  DBI::dbExecute(store$con, "PRAGMA foreign_keys = OFF")
  tamper(store, "DELETE FROM meta_sources")
  DBI::dbExecute(store$con, "PRAGMA foreign_keys = ON")
  expect_equal(check_everything(store$con, store$rules, NULL)$state, "failed")
  expect_equal(read_suspension(store$path)[c("scope", "reason")],
               list(scope = "writes", reason = "references_broken"))

  store <- checked_store()
  DBI::dbGetQuery(store$con, "PRAGMA wal_checkpoint(TRUNCATE)")
  DBI::dbDisconnect(store$con)
  overwrite <- function(page, pages) {
    file <- file(store$path, "r+b")
    on.exit(close(file))
    seek(file, 4096 * page, rw = "write")
    writeBin(as.raw(rep(255, 4096 * pages)), file)
  }
  # One page of data, near the end: the file still opens.
  overwrite(file.size(store$path) / 4096 - 3, 1)
  found <- with_maintenance(store$path, function(con) check_structure(con, "quick"))
  expect_false(found)
  expect_equal(read_suspension(store$path)[c("scope", "reason")],
               list(scope = "access", reason = "structure_damaged"))
  expect_error(open_database(store$path), class = "superset_database_error")
  expect_maintenance_error("suspended", with_maintenance(store$path, function(con) NULL))
  # So much that it does not even open. The answer is the same.
  unlink(suspension_file(store$path))
  overwrite(20, 30)
  expect_maintenance_error(
    "structure_damaged", with_maintenance(store$path, function(con) check_structure(con, "quick"))
  )
  expect_equal(read_suspension(store$path)[c("scope", "reason")],
               list(scope = "access", reason = "structure_damaged"))
  # Nothing was repaired or restored by itself.
  expect_length(list.files(dirname(store$path), "restore|replaced"), 0)
})

test_that("a check that runs out of time goes on later, and never says that it is complete", {
  store <- checked_store()
  local_constant("CONTENT_CHECK_STEP", 1L)
  ticks <- 0
  slow <- function() {
    ticks <<- ticks + 1 # nolint: assignment_linter.
    ticks
  }
  result <- content(store, seconds = 2, clock = slow)
  expect_equal(result$state, "interrupted")
  expect_true(integrity_status(store$con)$content_overdue)
  first <- sql(store, "SELECT progress, state FROM meta_integrity_checks WHERE kind = 'content'")
  expect_equal(first$state, "interrupted")
  expect_gt(first$progress, 0)
  rounds <- 1
  while (result$state == "interrupted" && rounds < 30) {
    result <- content(store, seconds = 2, clock = slow)
    rounds <- rounds + 1
  }
  expect_equal(result$state, "complete")
  expect_gt(rounds, 2)
  expect_equal(count_rows(store, "meta_integrity_checks WHERE kind = 'content'"), 1)

  # Something new in between: it starts again.
  content(store, seconds = 2, clock = slow)
  save_list(store, 5, id = "7")
  content(store, seconds = 2, clock = slow)
  expect_equal(count_rows(store, "meta_integrity_checks WHERE kind = 'content'"), 3)
})

test_that("something that writes during the check makes its result worthless", {
  store <- checked_store()
  other <- open_database(store$path)
  on.exit(DBI::dbDisconnect(other))
  real <- unfulfilled_directives
  local_constant("unfulfilled_directives", function(con, rules) {
    DBI::dbExecute(other, "UPDATE app_metadata SET value = 'x' WHERE key = 'instance'")
    set_metadata(other, "instance", random_id())
    real(con, rules)
  })
  expect_equal(content(store)$state, "interrupted")
})

test_that("a damaged suspension file suspends everything", {
  store <- local_store()
  writeLines("{", suspension_file(store$path))
  expect_equal(read_suspension(store$path)$scope, "access")
  expect_error(open_database(store$path), class = "superset_database_error")
  unlink(suspension_file(store$path))
  suspend_database(store$path, "access", "structure_damaged")
  suspend_database(store$path, "writes", "references_broken")
  expect_equal(read_suspension(store$path)$scope, "access")
})
