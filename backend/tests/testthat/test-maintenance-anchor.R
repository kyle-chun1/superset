# The list of deletions has to agree with the file beside the database and with the backup disk, and
# a restoration replaces exactly the database that the owner has seen.

deleted_vault <- function(env = parent.frame()) {
  store <- filled_vault(env)
  store$about <- back_up(store)
  delete_now(store, deletion_items("activity id:41"))
  store
}
# A whole copy that can be put in place of the database.
copy_of <- function(store) {
  file <- file.path(local_dir(parent.frame()), "copy.sqlite")
  DBI::dbExecute(store$con, "VACUUM INTO ?", params = list(file))
  con <- DBI::dbConnect(RSQLite::SQLite(), file)
  DBI::dbGetQuery(con, "PRAGMA journal_mode = WAL")
  DBI::dbDisconnect(con)
  file
}
# A synchronization as far as the first thing it does.
try_to_read <- function(store, backup = store$backup, mode = "incremental") {
  reached <- FALSE
  result <- with_coordinator(
    store$path, sync_settings(), mode, function(sync) reached <<- TRUE, base = local_dir(),
    use = list(config = store$config, backup = backup, source_root = repo_root)
  )
  if (reached) "reached" else result$reason
}

test_that("nothing is read or saved once the list of deletions was changed with SQL", {
  store <- deleted_vault()
  sound <- copy_of(store)
  expect_equal(try_to_read(store), "reached")
  for (damage in c(
    "DELETE FROM meta_deletion_suppressions",
    "UPDATE meta_deletion_suppressions SET identity_key = 'id:77'",
    "UPDATE meta_deletion_suppressions SET domain = 'daily_health'",
    "UPDATE meta_sources SET source_key = 'other'",
    "UPDATE meta_deletions SET requested_at = '2030-01-01T00:00:01Z'",
    "UPDATE meta_ledger_generations SET sha256 = replace(sha256, 'a', 'b')",
    "DELETE FROM meta_ledger_generations",
    "INSERT INTO meta_redactions SELECT deletion_id, 'activity_list', 'x', 1 FROM meta_deletions",
    "INSERT INTO meta_deletion_suppressions
       SELECT source_id, domain, 'id:99', deletion_id FROM meta_deletion_suppressions"
  )) {
    DBI::dbDisconnect(store$con)
    unlink(paste0(store$path, c("", "-wal", "-shm")))
    file.copy(sound, store$path)
    store <- reopened(store)
    DBI::dbExecute(store$con, "PRAGMA foreign_keys = OFF")
    run_sql(store, damage)
    DBI::dbExecute(store$con, "PRAGMA foreign_keys = ON")
    files <- ledger_files(store$backup$dir)
    expect_equal(try_to_read(store), "ledger_inconsistent", info = damage)
    expect_equal(try_to_read(store, mode = "local"), "ledger_inconsistent", info = damage)
    # The damage is not written to the backup disk as if it were the newest state.
    expect_maintenance_error("ledger_inconsistent", back_up(store))
    expect_maintenance_error("ledger_inconsistent", resume_now(store))
    expect_error(delete_now(store, deletion_items("activity id:42")), class = "maintenance_error")
    expect_maintenance_error("ledger_inconsistent", restore_plan(store, store$about$name))
    expect_equal(ledger_files(store$backup$dir), files)
    check_everything(store$con, store$rules, store$backup$dir)
    expect_false(is.null(read_suspension(store$path)))
    unlink(suspension_file(store$path))
  }
})

test_that("an older database at the same place is recognized", {
  store <- filled_vault()
  back_up(store)
  old <- copy_of(store)
  delete_now(store, deletion_items("activity id:41"))
  DBI::dbDisconnect(store$con)
  unlink(paste0(store$path, c("", "-wal", "-shm")))
  file.copy(old, store$path)
  store <- reopened(store)
  expect_equal(try_to_read(store), "ledger_inconsistent")
  # Also if the file beside it is the old one too: the backup disk is further.
  write_anchor(store$path, directives_state(store$con))
  expect_equal(try_to_read(store), "ledger_inconsistent")
  expect_maintenance_error("ledger_inconsistent", back_up(store))
})

test_that("an old, changed, missing or additional ledger on the disk stops the reading", {
  store <- deleted_vault()
  newest <- ledger_file(store$backup$dir, 2)
  kept <- paste0(newest, ".kept")
  file.copy(newest, kept)
  for (change in list(
    function() file.copy(ledger_file(store$backup$dir, 1), newest, overwrite = TRUE),
    function() unlink(newest),
    function() file.copy(newest, ledger_file(store$backup$dir, 3))
  )) {
    change()
    expect_equal(try_to_read(store), "ledger_inconsistent")
    unlink(c(newest, ledger_file(store$backup$dir, 3)))
    file.copy(kept, newest)
    expect_equal(try_to_read(store), "reached")
  }
  # Without the disk nothing says what the newest state is. Work without the provider goes on.
  away <- utils::modifyList(store$backup, list(dir = file.path(local_dir(), "away")))
  expect_equal(try_to_read(store, away), "backup_disk_missing")
  expect_equal(try_to_read(store, list(dir = NULL)), "backup_disk_missing")
  expect_equal(try_to_read(store, away, "local"), "reached")
})

test_that("a lost or damaged file is made again only from the newest ledger itself", {
  store <- deleted_vault()
  file <- anchor_file(store$path)
  verify <- function(identity = identities()$one) {
    look <- function(code = NULL) {
      verify_ledger(store$con, store$backup$dir, identity, repo_root, code)
    }
    preview <- look()
    expect_equal(preview$counts, list(deleted_items = 1, removed_fields = 0))
    expect_equal(anchor_problem(store$con), "ledger_unproven")
    expect_maintenance_error("confirmation_differs", look("000000000000"))
    look(preview$confirmation)$ledger_receipt
  }
  for (bad in list(NULL, "", "{}", "x", '{"format":"superset-directives/1","generation":2}')) {
    unlink(file)
    if (!is.null(bad)) writeLines(bad, file)
    expect_equal(try_to_read(store), "ledger_unproven")
    expect_maintenance_error("ledger_unproven", back_up(store))
    expect_maintenance_error("ledger_unproven", restore_plan(store, store$about$name))
    expect_maintenance_error("decryption_failed", verify(identities()$other))
    expect_equal(verify(), receipt_of(store, 2))
    expect_equal(try_to_read(store), "reached")
  }
  # A link could be changed from elsewhere.
  other <- file.path(local_dir(), "other")
  file.rename(file, other)
  file.symlink(other, file)
  expect_equal(try_to_read(store), "ledger_unproven")
  unlink(file)
  # It does not make a changed database good.
  run_sql(store, "DELETE FROM meta_deletion_suppressions")
  expect_maintenance_error("ledger_inconsistent", verify())
  expect_false(file.exists(file))
})

test_that("a file that contradicts the database is never replaced", {
  store <- deleted_vault()
  verify <- function() {
    verify_ledger(store$con, store$backup$dir, identities()$one, repo_root)
  }
  # Nothing to do.
  expect_equal(verify(), list(done = TRUE, ledger_receipt = receipt_of(store, 2)))
  file <- anchor_file(store$path)
  before <- readLines(file)
  # The list was changed, and somebody has encrypted a ledger that says the same.
  run_sql(store, "DELETE FROM meta_deletion_suppressions")
  text <- ledger_text(store$con, store$backup$dir, 2)
  target <- ledger_file(store$backup$dir, 2)
  unlink(target)
  encrypt_stream(store$backup$recipients, target, function(out) writeBin(charToRaw(text), out))
  run_sql(store, sprintf("UPDATE meta_ledger_generations SET sha256 = '%s' WHERE generation = 2",
                         file_sha256(target)))
  expect_maintenance_error("ledger_inconsistent", verify())
  expect_equal(readLines(file), before)
  expect_equal(try_to_read(store), "ledger_inconsistent")
  # Without the file, the receipt is another one than the owner has kept.
  kept <- paste0("2-", substr(jsonlite::fromJSON(before)$ledger$sha256, 1, 16))
  unlink(file)
  shown <- verify()
  expect_false(shown$ledger_receipt == kept)
  expect_equal(shown$counts$deleted_items, 0)
})

test_that("a list with rows that refer to nothing is not written", {
  store <- deleted_vault()
  DBI::dbExecute(store$con, "PRAGMA foreign_keys = OFF")
  run_sql(store, "UPDATE meta_deletion_suppressions SET source_id = 99")
  expect_maintenance_error("ledger_incomplete", ledger_text(store$con, store$backup$dir, 3))
})

test_that("a deletion that is interrupted anywhere is either complete later or was never begun", {
  store <- deleted_vault()
  folders <- c(dirname(store$path), store$backup$dir)
  kept <- file.path(local_dir(), c("database", "backups"))
  for (i in 1:2) {
    dir.create(kept[i])
    file.copy(list.files(folders[i], all.files = TRUE, no.. = TRUE, full.names = TRUE), kept[i],
              copy.mode = TRUE)
  }
  again <- function(env = parent.frame()) {
    DBI::dbDisconnect(store$con)
    for (i in 1:2) {
      unlink(list.files(folders[i], all.files = TRUE, no.. = TRUE, full.names = TRUE))
      file.copy(list.files(kept[i], all.files = TRUE, no.. = TRUE, full.names = TRUE), folders[i],
                copy.mode = TRUE)
    }
    reopened(store, env)
  }
  # Each of these is called once or more often on the way.
  for (step in c("write_private_json", "ledger_text", "add_ledger_generation", "settle_anchor",
                 "announce_directives", "announce_ledger", "record_ledger", "sync_to_disk")) {
    if (!exists(step, globalenv())) next
    for (number in 1:12) {
      store <- again()
      calls <- 0
      reached <- FALSE
      local({
        original <- get(step, globalenv())
        local_constant(step, function(...) {
          calls <<- calls + 1
          if (calls == number) {
            reached <<- TRUE
            stop("interrupted")
          }
          original(...)
        })
        try(delete_now(store, deletion_items("activity id:42")), silent = TRUE)
      })
      if (!reached) break
      info <- paste(step, number)
      gone <- !"id:42" %in% sql(store, "SELECT identity_key FROM raw_records")$identity_key
      listed <- "id:42" %in%
        sql(store, "SELECT identity_key FROM meta_deletion_suppressions")$identity_key
      # Reading goes on only if nothing has happened at all, or everything.
      if (try_to_read(store) == "reached") expect_equal(gone, listed, info = info)
      resumed <- resume_now(store)
      gone <- !"id:42" %in% sql(store, "SELECT identity_key FROM raw_records")$identity_key
      expect_equal(gone, listed, info = info)
      expect_false(listed && resumed$never_begun, info = info)
      expect_null(ledger_problem(store$con, store$backup$dir), info = info)
      expect_equal(try_to_read(store), "reached", info = info)
    }
  }
})

test_that("a receipt says which ledger was the newest when everything here is lost", {
  store <- deleted_vault()
  receipt <- receipt_of(store, 2)
  DBI::dbDisconnect(store$con)
  unlink(c(paste0(store$path, c("", "-wal", "-shm")), anchor_file(store$path)))
  for (wrong in c("2", "two", "2-", "02-0123456789abcdef", "2-0123456789abcdeg", "-1")) {
    expect_maintenance_error(
      "receipt_invalid", restore_plan(store, store$about$name, receipt = wrong)
    )
  }
  # The number is right, but somebody has encrypted another ledger with the public keys.
  expect_maintenance_error(
    "ledger_inconsistent", restore_plan(store, store$about$name, receipt = "2-0123456789abcdef")
  )
  expect_maintenance_error(
    "ledger_missing", restore_plan(store, store$about$name, receipt = "3-0123456789abcdef")
  )
  plan <- restore_plan(store, store$about$name, receipt = receipt)
  activate_now(store, plan$confirmation)
  store <- reopened(store)
  expect_equal(sql(store, "SELECT identity_key FROM raw_records")$identity_key, "id:42")
  expect_equal(try_to_read(store), "reached")
})

# ---- Activation ------------------------------------------------------------------------------

test_that("any change of what protects the owner makes a prepared restoration useless", {
  s <- local_stage()
  s$provider$add(invented_activity(1, "2030-06-10 10:00:00"))
  s$run("full")
  make_ready(s)
  authorize(s, "G1")
  delete_now(s, deletion_items("activity id:1"))
  name <- list_backups(s$backup$dir)$name[1]
  # The number of rows and the newest one stay the same in all of these.
  for (change in c(
    "UPDATE sync_coordinator SET cooldown_until = 1, cooldown_set_at = 0,
       cooldown_reason = 'rate_limited'",
    "UPDATE sync_coordinator SET halted_reason = 'recovery_unverified'",
    "UPDATE sync_coordinator SET fence = fence + 1",
    "UPDATE sync_requests SET counted_at = counted_at + 1
       WHERE request_id = (SELECT min(request_id) FROM sync_requests)",
    "UPDATE meta_stage_authorizations SET executions = executions + 1",
    "UPDATE meta_backups SET held_for = NULL",
    "UPDATE meta_restore_tests SET tested_at = '2031-01-01T00:00:00Z'",
    "UPDATE meta_ledger_generations SET published_at = '2031-01-01T00:00:00Z'"
  )) {
    plan <- restore_plan(s, name)
    counts <- data_state(s$con)
    expect_gt(run_sql(s, change), 0)
    expect_equal(data_state(s$con), counts, info = change)
    expect_maintenance_error("restore_unprepared", activate_now(s, plan$confirmation))
    expect_null(read_suspension(s$path))
    s <- reopened(s)
  }
})

test_that("a change in the last moment is found after the files were moved", {
  store <- filled_vault()
  about <- back_up(store)
  plan <- restore_plan(store, about$name)
  late <- "UPDATE sync_coordinator SET cooldown_until = 9e9, cooldown_set_at = 1,
             cooldown_reason = 'rate_limited'"
  original <- suspend_database
  local({
    # Another program writes after the check and before the exchange.
    local_constant("suspend_database", function(...) {
      other <- DBI::dbConnect(RSQLite::SQLite(), store$path)
      DBI::dbExecute(other, late)
      DBI::dbDisconnect(other)
      original(...)
    })
    expect_maintenance_error("restore_unprepared", activate_now(store, plan$confirmation))
  })
  expect_null(read_suspension(store$path))
  expect_length(list.files(dirname(store$path), "replaced"), 0)
  store <- reopened(store)
  expect_equal(sql(store, "SELECT cooldown_until AS c FROM sync_coordinator")$c, 9e9)
  # A program that still has it open could write into the file that is put aside.
  plan <- restore_plan(store, about$name)
  DBI::dbDisconnect(store$con)
  open <- DBI::dbConnect(RSQLite::SQLite(), store$path)
  DBI::dbGetQuery(open, "SELECT count(*) FROM sync_runs")
  expect_maintenance_error("busy", activate_now(store, plan$confirmation))
  DBI::dbDisconnect(open)
  activate_now(store, restore_plan(store, about$name)$confirmation)
  # The pause was in the replaced database, and is carried over.
  store <- reopened(store)
  expect_equal(sql(store, "SELECT cooldown_until AS c FROM sync_coordinator")$c, 9e9)
})

test_that("a newer ledger between the preview and the activation stops it", {
  store <- deleted_vault()
  plan <- restore_plan(store, store$about$name)
  file.copy(ledger_file(store$backup$dir, 2), ledger_file(store$backup$dir, 3))
  expect_maintenance_error("ledger_inconsistent", activate_now(store, plan$confirmation))
})
