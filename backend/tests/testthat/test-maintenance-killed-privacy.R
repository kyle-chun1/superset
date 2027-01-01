# Gate 10: a deletion or a redaction that is really killed, at each of its steps.

privacy_points <- list(
  list("before anything is noted", "begin_privacy_operation", "before", 1),
  list("before the note is saved", "begin_privacy_operation", "after", 1),
  list("before the ledger is written", "ledger_text", "before", 1),
  list("before the ledger has its name", "encrypt_stream", "after", 1),
  list("before the change", "apply_directive", "before", 1),
  list("in the middle of the change", "allow_history_change", "after", 1),
  list("after the change", "apply_directive", "after", 1),
  list("before the cleaning", "clean_storage", "before", 1),
  list("after the cleaning", "clean_storage", "after", 1)
)
for (point in privacy_points) {
  test_that(paste("a deletion killed", point[[1]]), {
    store <- filled_vault()
    old <- back_up(store)
    status <- killed_in(store, function(store) {
      delete_now(store, deletion_items("activity id:41"))
    }, point[[2]], point[[3]], point[[4]])
    expect_equal(status, -9)
    noted <- count_rows(store, "meta_deletions")
    there <- "id:41" %in% sql(store, "SELECT identity_key FROM raw_records")$identity_key
    # Nothing is gone that the disk outside does not know.
    if (!there) expect_true(file.exists(ledger_file(store$backup$dir, 2)))
    if (nrow(open_deletions(store$con)) > 0) {
      expect_maintenance_error("privacy_pending", back_up(store))
    }
    if (noted == 0) {
      expect_true(there)
      delete_now(store, deletion_items("activity id:41"))
    } else {
      expect_equal(resume_now(store)$cleanup, "complete")
    }
    expect_equal(count_rows(store, "meta_deletions"), 1)
    expect_equal(count_rows(store, "meta_history_exception"), 0)
    expect_length(left_in_files(store, "DELETEDMARK"), 0)
    expect_equal(sql(store, "SELECT identity_key FROM raw_records")$identity_key, "id:42")
    expect_sound_canonical_layer(store, deleted = TRUE)
    expect_equal(tested_restore(store, old$name)$rows$raw_records, 1)
    expect_error(run_sql(store, "DELETE FROM raw_record_revisions"), "protected")
  })
  test_that(paste("a redaction killed", point[[1]]), {
    store <- filled_vault()
    back_up(store)
    rules <- rules_without("activity_list activityName", "activity_detail activityName")
    redact <- function(store, dir) {
      rules <- load_rules(dir, privacy_policy = "2", dictionary = "2")
      redact_history(store$con, store$config, store$backup, repo_root, rules,
                     preview_redaction(store$con, rules)$confirmation)
    }
    status <- killed_in(store, redact, point[[2]], point[[3]], point[[4]], rules$definitions_dir)
    expect_equal(status, -9)
    if (count_rows(store, "meta_deletions") == 0) {
      redact(store, rules$definitions_dir)
    } else {
      expect_equal(resume_now(store, rules)$cleanup, "complete")
    }
    expect_equal(count_rows(store, "meta_deletions"), 1)
    expect_length(c(left_in_files(store, "DELETEDMARK"), left_in_files(store, "KEPTMARK")), 0)
    expect_equal(count_rows(store, "raw_record_revisions"), 2)
    expect_sound_canonical_layer(store)
    expect_equal(check_content(store$con, rules)$state, "complete")
    expect_null(read_suspension(store$path))
  })
}
