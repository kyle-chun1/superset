# Restoration: what it refuses, and what it takes over.

small_store <- function(env = parent.frame()) {
  store <- local_vault(env)
  ingest(store, "activity_list", json_list(list_activity("41"), list_activity("42")))
  normalize(store)
  store
}
backup_file <- function(store, name, end = ".age") file.path(store$backup$dir, paste0(name, end))
# A backup whose content was changed by somebody with both public keys, which are not secret.
forge <- function(store, about, change_text = identity, change_archive = NULL) {
  folder <- local_dir()
  text <- decrypt_stream(identities()$one, backup_file(store, about$name), function(input) {
    read_archive(input, folder, 1e9)
  })
  database <- file.path(folder, ARCHIVE_DATABASE)
  file <- backup_file(store, about$name)
  unlink(file)
  encrypt_stream(store$backup$recipients, file, function(out) {
    if (is.null(change_archive)) {
      write_archive(out, change_text(text), database)
    } else {
      change_archive(out, text, database)
    }
  })
  public <- jsonlite::fromJSON(backup_file(store, about$name, ".json"))
  public$bytes <- file.size(file)
  public$sha256 <- file_sha256(file)
  write_private_json(public, backup_file(store, about$name, ".json"))
}

test_that("the active database is untouched until the confirmation, and kept after it", {
  store <- small_store()
  about <- back_up(store)
  ingest(store, "activity_list", json_list(list_activity("43")), 1)
  normalize(store)
  before <- file_sha256(store$path)
  state <- data_state(store$con)
  plan <- restore_plan(store, about$name)
  expect_equal(data_state(store$con), state)
  expect_equal(plan$rows$raw_records, 2)
  expect_maintenance_error("confirmation_differs", activate_now(store, "000000000000"))
  store <- reopened(store)
  expect_equal(count_rows(store, "raw_records"), 3)
  # Something has changed since the preview.
  ingest(store, "activity_list", json_list(list_activity("44")), 2)
  expect_maintenance_error("restore_unprepared", activate_now(store, plan$confirmation))
  store <- reopened(store)
  expect_equal(count_rows(store, "raw_records"), 4)
  plan <- restore_plan(store, about$name)
  # The prepared file itself was changed.
  cat("x", file = file.path(restore_folder(store$path), ARCHIVE_DATABASE), append = TRUE)
  expect_maintenance_error("restore_unprepared", activate_now(store, plan$confirmation))
  plan <- restore_plan(store, about$name)
  activate_now(store, plan$confirmation)
  old <- leftover_copies(store$path)
  expect_gt(length(old), 0)
  new <- reopened(store)
  expect_equal(count_rows(new, "raw_records"), 2)
  expect_false(file.exists(restore_folder(store$path)))
  expect_sound_raw_layer(new)
})

test_that("damaged, cut, exchanged and forged backups are refused", {
  store <- small_store()
  about <- back_up(store)
  file <- backup_file(store, about$name)
  sound <- readBin(file, "raw", file.size(file))
  description <- readLines(backup_file(store, about$name, ".json"))
  refused <- function(code) {
    expect_maintenance_error(code, restore_plan(store, about$name))
    expect_false(file.exists(restore_folder(store$path)))
    unlink(file)
    writeBin(sound, file)
    writeLines(description, backup_file(store, about$name, ".json"))
  }
  changed <- sound
  changed[length(sound) - 5000] <- xor(changed[length(sound) - 5000], as.raw(1))
  writeBin(changed, file)
  refused("backup_damaged")
  writeBin(sound[seq_len(length(sound) - 70000)], file)
  refused("backup_damaged")
  # Also if the public description was changed to fit.
  lie <- function() {
    public <- jsonlite::fromJSON(description)
    public$bytes <- file.size(file)
    public$sha256 <- file_sha256(file)
    write_private_json(public, backup_file(store, about$name, ".json"))
  }
  writeBin(changed, file)
  lie()
  refused("decryption_failed")
  writeBin(sound[seq_len(length(sound) - 70000)], file)
  lie()
  refused("decryption_failed")
  # Another backup under this name.
  Sys.sleep(1.1)
  other <- back_up(store)
  file.copy(backup_file(store, other$name), file, overwrite = TRUE)
  lie()
  refused("backup_damaged")
  # A link instead of the file.
  unlink(file)
  file.symlink(backup_file(store, other$name), file)
  expect_maintenance_error("backup_unknown", restore_plan(store, about$name))
  unlink(file)
  writeBin(sound, file)

  # Content that only somebody with the public keys could write.
  forge(store, about, function(text) sub('"rows":[{]', '"rows":{"extra":1,', text))
  refused("backup_damaged")
  forge(store, about, function(text) {
    sub('"environment":"test"', '"environment":"production"', text)
  })
  refused("environment_differs")
  forge(store, about, function(text) "not JSON")
  refused("backup_damaged")
  header <- function(name, size, kind = "0") {
    bytes <- tar_header(name, size)
    bytes[157] <- charToRaw(kind)
    bytes[149:156] <- charToRaw(strrep(" ", 8))
    bytes[149:156] <- c(charToRaw(octal(sum(as.integer(bytes)), 6)), as.raw(c(0, 32)))
    bytes
  }
  archive <- function(...) {
    parts <- list(...)
    function(out, text, database) for (part in parts) writeBin(part, out)
  }
  member <- function(name, size = 4, kind = "0") {
    c(header(name, size, kind), charToRaw("{}  "), raw(508))
  }
  for (bad in list(
    archive(member("../manifest.json")), archive(member("/etc/x")), archive(raw(0)),
    archive(member("manifest.json", kind = "2")), archive(member("manifest.json", kind = "5")),
    archive(member("manifest.json"), member("manifest.json")),
    archive(member("manifest.json"), member("other.sqlite")),
    archive(member("manifest.json"), header("superset.sqlite", 8^11 - 1)),
    archive(member("manifest.json"), member("superset.sqlite"), raw(1024), as.raw(1)),
    archive(member("manifest.json"), member("superset.sqlite"), raw(512)),
    archive(as.raw(rep(65, 2000)))
  )) {
    unlink(file)
    writeBin(sound, file)
    forge(store, about, change_archive = bad)
    expect_error(restore_plan(store, about$name), class = "maintenance_error")
    expect_false(file.exists(restore_folder(store$path)))
  }
  expect_length(list.files(dirname(store$path), "superset.sqlite|etc"), 0)
})

test_that("a wrong identity, or one that others can read, opens nothing", {
  store <- small_store()
  about <- back_up(store)
  expect_maintenance_error(
    "decryption_failed", restore_plan(store, about$name, identities()$other)
  )
  copy <- file.path(local_dir(), "identity")
  file.copy(identities()$one, copy)
  Sys.chmod(copy, "644")
  expect_maintenance_error("identity_unsafe", restore_plan(store, about$name, copy))
  expect_maintenance_error("identity_unsafe", restore_plan(store, about$name, "/nonexistent"))
})

test_that("a missing, old or damaged ledger stops a restoration", {
  store <- small_store()
  about <- back_up(store)
  delete_now(store, deletion_items("activity id:41"))
  newest <- ledger_file(store$backup$dir, 2)
  first <- ledger_file(store$backup$dir, 1)
  expect_true(all(file.exists(c(first, newest))))
  away <- paste0(newest, ".away")
  attempt <- function(code, ...) {
    expect_maintenance_error(code, restore_plan(store, about$name, ...))
  }
  file.rename(newest, away)
  attempt("ledger_missing")
  # The old one under the new name.
  file.copy(first, newest)
  attempt("ledger_inconsistent")
  unlink(newest)
  writeBin(as.raw(1:100), newest)
  attempt("decryption_failed")
  unlink(newest)
  # Newer than what the database knows: somebody else has written here.
  file.rename(away, newest)
  file.copy(newest, ledger_file(store$backup$dir, 3))
  attempt("ledger_inconsistent")
  unlink(ledger_file(store$backup$dir, 3))
  # An older one that is there but not the same any more.
  sound <- readBin(first, "raw", file.size(first))
  writeBin(rev(sound), first)
  attempt("ledger_inconsistent")
  writeBin(sound, first)
  expect_equal(restore_plan(store, about$name)$directives, 1)
  # One that is gone is no problem, because each one is complete.
  unlink(first)
  expect_equal(restore_plan(store, about$name)$directives, 1)
})

test_that("without a readable database the owner has to name the ledger, and Garmin stays off", {
  store <- small_store()
  about <- back_up(store)
  delete_now(store, deletion_items("activity id:41"))
  DBI::dbDisconnect(store$con)
  writeBin(as.raw(rep(1, 5000)), store$path)
  unlink(paste0(store$path, c("-wal", "-shm")))
  expect_maintenance_error("ledger_expected", restore_plan(store, about$name))
  expect_maintenance_error("ledger_missing", restore_plan(
    store, about$name, receipt = receipt_of(store, 3)
  ))
  # A number that is too small must not hide the newer file.
  expect_maintenance_error("ledger_missing", restore_plan(
    store, about$name, receipt = receipt_of(store, 1)
  ))
  plan <- restore_plan(store, about$name, receipt = receipt_of(store, 2))
  expect_equal(plan$active$state, "unreadable")
  activate_now(store, plan$confirmation)
  store <- reopened(store)
  expect_equal(sql(store, "SELECT identity_key FROM raw_records")$identity_key, "id:42")
  expect_equal(sql(store, "SELECT halted_reason AS r FROM sync_coordinator")$r,
               "recovery_unverified")
})

test_that("requests, pauses, refusals and stages survive a restoration", {
  s <- local_stage()
  make_ready(s)
  authorize(s, "G1")
  old <- back_up(s)
  s$run("incremental", domains = "daily")
  s$provider$answer <- function(request, number) respond("", 429L, `retry-after` = "36000")
  s$time$pass(600)
  s$run("incremental", domains = "daily")
  used <- requests_used(s$con, s$time$wall)
  before <- sql(s, "SELECT * FROM sync_coordinator")
  expect_gt(sum(used$day), 2)
  # The synthetic clock also counts for what a restoration keeps.
  local_constant("Sys.time", function() as.POSIXct(s$time$wall, origin = "1970-01-01"))
  plan <- restore_plan(s, old$name)
  activate_now(s, plan$confirmation)
  rm("Sys.time", envir = globalenv())
  new <- reopened(s)
  after <- sql(new, "SELECT * FROM sync_coordinator")
  expect_equal(after$cooldown_until, before$cooldown_until)
  expect_gt(after$fence, before$fence)
  expect_equal(after$held, 0)
  expect_equal(requests_used(new$con, s$time$wall)[c("category", "hour", "day")],
               used[c("category", "hour", "day")])
  # The authorization was in the copy, and is of no use any more.
  expect_equal(sql(new, "SELECT end_reason AS r FROM meta_stage_authorizations")$r, "restored")
  expect_false(is.na(get_metadata(new$con, "instance")))
})

test_that("nothing can be written between the last comparison and the exchange", {
  store <- small_store()
  about <- back_up(store)
  plan <- restore_plan(store, about$name)
  DBI::dbDisconnect(store$con)
  compare <- restore_fingerprint
  locked <- NULL
  local({
    # Right after the comparison of the moved file, another program tries to write a pause into it.
    local_constant("restore_fingerprint", function(con) {
      found <- compare(con)
      file <- database_file(con)
      if (grepl("[.]replaced-", file)) {
        locked <<- tryCatch(callr::r(function(file) {
          other <- DBI::dbConnect(RSQLite::SQLite(), file)
          on.exit(DBI::dbDisconnect(other))
          DBI::dbExecute(other, "UPDATE sync_coordinator SET halted_reason = 'revoked'")
        }, list(file)), error = function(e) "locked")
      }
      found
    })
    activate_restore(store$config, store$backup, repo_root, plan$confirmation)
  })
  expect_equal(locked, "locked")
})

test_that("another copy than the confirmed one never stays in place", {
  store <- small_store()
  about <- back_up(store)
  plan <- restore_plan(store, about$name)
  DBI::dbDisconnect(store$con)
  before <- file_sha256(store$path)
  staged <- file.path(restore_folder(store$path), ARCHIVE_DATABASE)
  check <- while_unchanged
  local({
    local_constant("while_unchanged", function(config, path, fingerprint, fn) {
      check(config, path, fingerprint, function() {
        with_staged(staged, function(con) {
          DBI::dbExecute(con, "UPDATE sync_coordinator SET fence = fence + 1000")
        })
        fn()
      })
    })
    expect_maintenance_error("restore_unprepared", activate_restore(
      store$config, store$backup, repo_root, plan$confirmation
    ))
  })
  expect_null(read_suspension(store$path))
  expect_equal(file_sha256(store$path), before)
  # And the restoration can simply be repeated.
  store <- reopened(store)
  activate_now(store, restore_plan(store, about$name)$confirmation)
  expect_equal(count_rows(reopened(store), "raw_records"), 2)
})

test_that("a prepared copy that disappears leaves the database where it is", {
  store <- small_store()
  about <- back_up(store)
  plan <- restore_plan(store, about$name)
  DBI::dbDisconnect(store$con)
  before <- file_sha256(store$path)
  exchange <- exchange_databases
  staged <- file.path(restore_folder(store$path), ARCHIVE_DATABASE)
  activate <- function() {
    activate_restore(store$config, store$backup, repo_root, plan$confirmation)
  }
  local({
    local_constant("exchange_databases", function(config) {
      unlink(staged)
      exchange(config)
    })
    expect_maintenance_error("restore_unprepared", activate())
  })
  expect_equal(file_sha256(store$path), before)
  expect_null(read_suspension(store$path))
})

test_that("a restoration that was interrupted keeps everything else out", {
  store <- small_store()
  about <- back_up(store)
  plan <- restore_plan(store, about$name)
  DBI::dbDisconnect(store$con)
  # The database is gone in the middle of it: a new one must not be created.
  file.rename(store$path, paste0(store$path, ".lost"))
  expect_error(initialize_database(store$config, migrations_dir),
               class = "superset_database_error")
  expect_false(file.exists(store$path))
  file.rename(paste0(store$path, ".lost"), store$path)
  store <- reopened(store)
  suspend_database(store$path, "access", "restoring", staged_sha256 = plan$staged_sha256,
                   stamp = "20300101T000000Z", fingerprint = plan$fingerprint,
                   directives_state = plan$directives_state)
  expect_error(open_database(store$path), class = "superset_database_error")
  expect_maintenance_error("suspended", restore_plan(store, about$name))
  expect_maintenance_error("suspended", with_maintenance(store$path, function(con) NULL))
  DBI::dbDisconnect(store$con)
  continue_restore(store$config)
  expect_null(read_suspension(store$path))
  expect_maintenance_error("restore_unprepared", continue_restore(store$config))
  expect_equal(count_rows(reopened(store), "raw_records"), 2)
})

# ---- Found by the independent review ---------------------------------------------------------

test_that("an unfinished deletion stops a restoration, whatever number the owner states", {
  store <- filled_vault()
  old <- back_up(store)
  local({
    local_constant("ledger_text", function(...) stop("interrupted"))
    expect_error(delete_now(store, deletion_items("activity id:41")), "interrupted")
  })
  expect_equal(nrow(open_deletions(store$con)), 1)
  for (number in list(NULL, 1)) {
    expect_maintenance_error(
      "privacy_pending", restore_plan(store, old$name, receipt = receipt_of(store, number))
    )
  }
  expect_false(dir.exists(restore_folder(store$path)))
  resume_now(store)
  plan <- restore_plan(store, old$name)
  activate_now(store, plan$confirmation)
  store <- reopened(store)
  expect_equal(sql(store, "SELECT identity_key FROM raw_records")$identity_key, "id:42")
})

test_that("a readable database of another environment is not taken for a damaged one", {
  store <- filled_vault()
  old <- back_up(store)
  run_sql(store, "UPDATE app_metadata SET value = 'production' WHERE key = 'environment'")
  error <- expect_error(restore_plan(store, old$name, receipt = receipt_of(store, 1)),
                        class = "superset_database_error")
  expect_match(conditionMessage(error), "production")
})

test_that("a suspension never ends before the exchange has a journal", {
  store <- filled_vault()
  old <- back_up(store)
  plan <- restore_plan(store, old$name)
  suspend_database(store$path, "access", "structure_damaged")
  local({
    local_constant("write_private_json", function(...) stop("interrupted"))
    expect_error(activate_now(store, plan$confirmation), "interrupted")
  })
  expect_equal(read_suspension(store$path)$reason, "structure_damaged")
  activate_now(store, plan$confirmation)
  expect_null(read_suspension(store$path))
})

test_that("a prepared restoration leaves no plain copy of what is deleted afterwards", {
  store <- filled_vault()
  old <- back_up(store)
  restore_plan(store, old$name)
  expect_true(any(grepl(ARCHIVE_DATABASE, leftover_copies(store$path))))
  expect_equal(delete_now(store, deletion_items("activity id:41"))$cleanup, "complete")
  expect_false(dir.exists(restore_folder(store$path)))
  expect_length(left_in_files(store, "DELETEDMARK"), 0)
  # One that is not wanted can be removed without a deletion.
  new <- back_up(store)
  restore_plan(store, new$name)
  confirmation <- preview_removal(
    store$con, store$config, store$backup, repo_root, "leftover"
  )$confirmation
  remove_files(store$con, store$config, store$backup, repo_root, "leftover", confirmation)
  expect_false(dir.exists(restore_folder(store$path)))
})

# The file exchanged for another one, without its journal.
replace_file <- function(store, bytes) {
  unlink(paste0(store$path, c("", "-wal", "-shm")))
  writeBin(bytes, store$path)
}

test_that("any damage of the active database leaves the way to a backup open", {
  store <- filled_vault()
  about <- back_up(store)
  DBI::dbGetQuery(store$con, "PRAGMA wal_checkpoint(TRUNCATE)")
  DBI::dbDisconnect(store$con)
  sound <- readBin(store$path, "raw", file.size(store$path))
  size <- length(sound)
  put <- function(at, bytes) replace(sound, at, bytes)
  text <- grepRaw("CREATE TABLE raw_records", sound, fixed = TRUE)
  for (bytes in list(
    raw(0), sound[1:100], sound[1:5000], sound[1:(size %/% 2)], put(1:16, as.raw(1)),
    put(17:18, as.raw(c(0, 7))), put(19:20, as.raw(1)), put(19:20, as.raw(9)),
    put(45:48, as.raw(c(0, 0, 0, 99))), put(text:(text + 5), charToRaw("XREATE")),
    put(101:4096, as.raw(255)), put(size %/% 2 + 0:20000, as.raw(255))
  )) {
    replace_file(store, bytes)
    # Nobody may go on with it, and the command says so with a fixed text.
    expect_error(
      with_maintenance(store$path, function(con) {
        if (!check_structure(con, "full")) maintenance_abort("structure_damaged")
      }), class = "maintenance_structure_damaged"
    )
    expect_equal(read_suspension(store$path)$scope, "access")
    expect_maintenance_error("ledger_expected", restore_plan(store, about$name))
    plan <- restore_plan(store, about$name, receipt = receipt_of(store, 1))
    expect_equal(plan$active$state, "unreadable")
    activate_now(store, plan$confirmation)
    expect_null(read_suspension(store$path))
    expect_equal(with_database(store$path, function(con) {
      DBI::dbGetQuery(con, "SELECT count(*) AS n FROM raw_records")$n
    }), 2)
  }
})

test_that("a whole copy that lacks only the mode does not hide an unfinished deletion", {
  store <- filled_vault()
  about <- back_up(store)
  local({
    local_constant("ledger_text", function(...) stop("interrupted"))
    expect_error(delete_now(store, deletion_items("activity id:41")), "interrupted")
  })
  copy <- file.path(local_dir(), "copy.sqlite")
  DBI::dbExecute(store$con, "VACUUM INTO ?", params = list(copy))
  DBI::dbDisconnect(store$con)
  replace_file(store, readBin(copy, "raw", file.size(copy)))
  expect_maintenance_error(
    "privacy_pending", restore_plan(store, about$name, receipt = receipt_of(store, 1))
  )
})

test_that("a broken reference makes nothing forgotten", {
  store <- filled_vault()
  about <- back_up(store)
  until <- as.numeric(Sys.time()) + 10 * 86400
  run_sql(store, "UPDATE sync_coordinator SET cooldown_set_at = %f, cooldown_until = %f,
                    cooldown_reason = 'rate_limited'", until - 11 * 86400, until)
  local({
    local_constant("ledger_text", function(...) stop("interrupted"))
    expect_error(delete_now(store, deletion_items("activity id:41")), "interrupted")
  })
  DBI::dbExecute(store$con, "PRAGMA foreign_keys = OFF")
  run_sql(store, "INSERT INTO sync_absence_checks VALUES (999, 999, '2030-01-01T00:00:00Z')")
  DBI::dbExecute(store$con, "PRAGMA foreign_keys = ON")
  expect_false(check_structure(store$con, "full"))
  expect_equal(read_suspension(store$path)$reason, "references_broken")
  expect_maintenance_error(
    "privacy_pending", restore_plan(store, about$name, receipt = receipt_of(store, 1))
  )
  # The owner can end the deletion first, and then restore.
  result <- run_admin_command("resume", function() {
    list(config = store$config, backup = store$backup, source_root = repo_root)
  }, migrations_dir, definitions_dir)
  expect_equal(result$status, 0L)
  plan <- restore_plan(store, about$name)
  expect_equal(plan$active$state, "readable")
  activate_now(store, plan$confirmation)
  store <- reopened(store)
  expect_equal(sql(store, "SELECT identity_key FROM raw_records")$identity_key, "id:42")
  owner <- sql(store, "SELECT cooldown_until, halted_reason FROM sync_coordinator")
  expect_equal(owner$cooldown_until, until, tolerance = 1e-6)
  expect_true(is.na(owner$halted_reason))
})

test_that("a damaged text in an old backup cannot carry a removed field back", {
  store <- local_vault()
  save_list(store, 0, id = "41", activityName = quoted("DELETEDMARK"))
  normalize(store)
  old <- back_up(store)
  rules <- rules_without("activity_list activityName")
  preview <- preview_redaction(store$con, rules)
  redact_history(store$con, store$config, store$backup, repo_root, rules, preview$confirmation)
  # As if the record had been damaged in the backup.
  store$rules <- rules
  local_constant("migrate_database", local({
    original <- migrate_database
    function(con, ...) {
      result <- original(con, ...)
      DBI::dbExecute(con, "DROP TRIGGER raw_record_revisions_no_update")
      DBI::dbExecute(con, "UPDATE raw_record_revisions
                           SET payload = replace(payload, 'activityName', 'activityNamX')")
      result
    }
  }))
  expect_error(restore_plan(store, old$name), class = "ingest_payload_damaged")
  expect_false(dir.exists(restore_folder(store$path)))
})

test_that("a damaged list of deletions is never written to the backup disk", {
  for (damage in c(
    "DELETE FROM meta_sources",
    "INSERT INTO meta_deletion_suppressions (source_id, domain, identity_key, deletion_id)
       VALUES (1, 'activity', 'id:99', '00000000-0000-4000-8000-000000000099')"
  )) {
    store <- filled_vault()
    about <- back_up(store)
    # One deletion is complete, another one was interrupted.
    delete_now(store, deletion_items("activity id:41"))
    local({
      local_constant("ledger_text", function(...) stop("interrupted"))
      expect_error(delete_now(store, deletion_items("activity id:42")), "interrupted")
    })
    DBI::dbExecute(store$con, "PRAGMA foreign_keys = OFF")
    run_sql(store, damage)
    DBI::dbExecute(store$con, "PRAGMA foreign_keys = ON")
    files <- ledger_files(store$backup$dir)
    expect_maintenance_error("ledger_inconsistent", resume_now(store))
    expect_equal(ledger_files(store$backup$dir), files)
    expect_maintenance_error("privacy_pending", restore_plan(store, about$name))
    # What the guide says: move it away, and name the newest ledger.
    DBI::dbDisconnect(store$con)
    for (end in c("", "-wal", "-shm")) {
      if (file.exists(paste0(store$path, end))) {
        file.rename(paste0(store$path, end), file.path(store$backup$dir, paste0("away", end)))
      }
    }
    plan <- restore_plan(store, about$name, receipt = receipt_of(store, max(files)))
    activate_now(store, plan$confirmation)
    store <- reopened(store)
    expect_equal(sql(store, "SELECT identity_key FROM raw_records")$identity_key, "id:42")
    delete_now(store, deletion_items("activity id:42"))
    expect_equal(count_rows(store, "raw_records"), 0)
  }
})
