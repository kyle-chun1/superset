test_that("a backup is encrypted for both keys, and each key alone restores it", {
  store <- local_vault()
  secret <- list_activity("41", activityName = quoted("SECRETMARK"))
  ingest(store, "activity_list", json_list(secret))
  normalize(store)
  about <- back_up(store)
  files <- list.files(store$backup$dir, full.names = TRUE)
  expect_setequal(basename(files), c(
    DESTINATION_FILE, paste0(about$name, c(".age", ".json")), "superset-ledger-00000001.age"
  ))
  for (file in files) {
    bytes <- readBin(file, "raw", file.size(file))
    expect_length(grepRaw("SECRETMARK", bytes), 0)
    expect_equal(format(file.mode(file)), "600")
  }
  for (identity in identities()[c("one", "two")]) {
    tested <- test_restore(
      store$con, store$config, store$backup, repo_root, store$rules, migrations_dir, identity,
      about$name
    )
    expect_equal(tested$rows$raw_records, 1)
  }
  expect_equal(backup_status(store$con)$identities_tested, 2)
  expect_maintenance_error("decryption_failed", test_restore(
    store$con, store$config, store$backup, repo_root, store$rules, migrations_dir,
    identities()$other, about$name
  ))
  # Nothing unencrypted stays behind.
  expect_length(list.files(dirname(store$path), "[.]work-", all.files = TRUE), 0)
})

test_that("a deletion is complete and stays so after an old backup is restored", {
  store <- local_vault()
  ingest(store, "activity_list", json_list(list_activity("41"), list_activity("42")))
  normalize(store)
  old <- back_up(store)
  items <- deletion_items("activity id:41")
  expect_maintenance_error("confirmation_differs", delete_items(
    store$con, store$config, store$backup, repo_root, store$rules, items, "000000000000"
  ))
  expect_equal(count_rows(store, "meta_deletions"), 0)
  result <- delete_now(store, items)
  expect_equal(result$cleanup, "complete")
  expect_equal(result$counts$observations, 1)
  expect_equal(sql(store, "SELECT identity_key FROM raw_records")$identity_key, "id:42")
  expect_equal(sql(store, "SELECT identity_key FROM core_observations")$identity_key, "id:42")
  expect_sound_raw_layer(store, deleted = TRUE)

  plan <- prepare_restore(
    store$config, store$backup, repo_root, store$rules, migrations_dir, identities()$two, old$name
  )
  expect_equal(plan$directives, 1)
  activate_restore(store$config, plan$confirmation)
  store <- reopened(store)
  expect_equal(sql(store, "SELECT identity_key FROM raw_records")$identity_key, "id:42")
  expect_equal(count_rows(store, "meta_deletion_suppressions"), 1)
  expect_sound_raw_layer(store, deleted = TRUE)
  expect_null(read_suspension(store$path))
})

test_that("only history of a begun deletion can be changed", {
  store <- local_store()
  ingest(store, "activity_list", json_list(list_activity("41")))
  normalize(store)
  for (table in c("raw_record_revisions", "raw_validations", "core_observation_versions",
                  "core_observation_lineage")) {
    expect_error(run_sql(store, "DELETE FROM %s", table), "history is protected")
  }
  expect_error(run_sql(store, "UPDATE raw_record_revisions SET payload = '{}'"), "protected")
  expect_error(run_sql(
    store, "INSERT OR REPLACE INTO raw_record_revisions SELECT * FROM raw_record_revisions"
  ), "protected")
})
