# Gate 10: processes that are really killed in the middle of a backup. Each is a small child process
# of this test and kills only itself.

for (point in list(
  list("before the ledger is encrypted", "encrypt_stream", "before", 1),
  list("before the ledger has its name", "encrypt_stream", "after", 1),
  list("with an unencrypted copy on the disk", "describe_snapshot", "after", 1),
  list("after the encryption", "encrypt_stream", "after", 2),
  list("between the description and the name", "write_private_json", "after", 1),
  list("before the database knows of it", "record_backup", "before", 1)
)) {
  test_that(paste("a backup killed", point[[1]]), {
    store <- filled_vault()
    state <- data_state(store$con)
    status <- killed_in(store, function(store) back_up(store), point[[2]], point[[3]], point[[4]])
    expect_equal(status, -9)
    expect_equal(count_rows(store, "meta_backups"), 0)
    expect_equal(count_rows(store, "raw_records"), 2)
    # Whatever has the name of a backup is a complete one.
    for (name in list_backups(store$backup$dir)$name) {
      expect_equal(tested_restore(store, name)$rows$raw_records, 2)
    }
    Sys.sleep(1.05)
    made <- with_maintenance(store$path, function(con) back_up(store))
    expect_length(left_behind(store), 0)
    expect_equal(tested_restore(store, made$name)$rows$raw_records, 2)
    expect_true(check_structure(store$con, "full"))
  })
}
