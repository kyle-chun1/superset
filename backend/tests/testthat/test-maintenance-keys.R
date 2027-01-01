# The place for backups, the two keys, and the removal of backups.

test_that("a place for backups is refused unless it is a plain folder of its own", {
  store <- local_store()
  config <- test_config(dirname(store$path))
  keys <- unname(identities()$keys[1:2])
  place <- function(dir, config_ = config, ...) {
    set_up_destination(
      store$con, config_, list(dir = dir, recipients = keys, problem = NULL), repo_root, ...
    )
  }
  expect_maintenance_error("destination_unset", place(NULL))
  expect_maintenance_error("destination_missing", place("/nonexistent/backups"))
  expect_maintenance_error("destination_unsafe", place(normalizePath(repo_root)))
  real <- normalizePath(local_dir())
  link <- file.path(normalizePath(local_dir()), "link")
  file.symlink(real, link)
  expect_maintenance_error("destination_unsafe", place(link))
  # A real database needs a separate disk. This folder is on the same one.
  other <- config
  other$environment <- "production"
  for (confirmed in c(FALSE, TRUE)) {
    local({
      local_constant("volume_facts", function(path) {
        list(id = c(path), disks = "disk0", encrypted = TRUE, owners = TRUE)
      })
      expect_maintenance_error("destination_not_separate", place(real, other, confirmed))
    })
  }
  local({
    local_constant("volume_facts", function(path) UNKNOWN_VOLUME)
    expect_maintenance_error("destination_unverified", place(real, other))
  })
  for (owners in c(FALSE, NA)) {
    local({
      local_constant("volume_facts", function(path) {
        utils::modifyList(separate_volumes(path), list(owners = owners))
      })
      expect_maintenance_error("destination_ownerless", place(real, other))
    })
  }
  expect_length(list.files(real), 0)
  file.create(file.path(real, "superset-backup-x"))
  expect_maintenance_error("destination_used", place(real))
  unlink(file.path(real, "superset-backup-x"))
  expect_equal(place(real)$independence, "synthetic")
  # It belongs to this database now, and a synthetic place never serves a real one.
  second <- local_store()
  expect_maintenance_error("destination_used", set_up_destination(
    second$con, test_config(dirname(second$path)),
    list(dir = real, recipients = keys, problem = NULL), repo_root
  ))
  local({
    local_constant("volume_facts", separate_volumes)
    # The volume is not the one that was noted.
    expect_maintenance_error("destination_missing", open_destination(
      store$con, other, list(dir = real, recipients = keys, problem = NULL), repo_root
    ))
  })
})

test_that("two partitions of one disk are one disk, and an unknown one is no answer", {
  disks <- function(...) {
    known <- list(...)
    function(path) known[[path]]
  }
  separate <- function(...) on_separate_disks("a", "b", disks(...))
  expect_true(separate(a = "disk0", b = "disk4"))
  expect_false(separate(a = "disk0", b = "disk0"))
  expect_false(separate(a = c("disk0", "disk1"), b = "disk1"))
  expect_true(is.na(separate(a = "disk0", b = NA_character_)))
  expect_true(is.na(separate(a = "disk0", b = character())))
  # This computer itself: the temporary folder and the home folder.
  here <- physical_disks(tempdir())
  expect_true(length(here) >= 1)
})

test_that("keys that are missing, equal, damaged or private are refused", {
  store <- local_vault()
  keys <- store$backup$recipients
  damaged <- sub(".$", if (endsWith(keys[2], "q")) "p" else "q", keys[2])
  for (bad in list(character(), keys[1], keys[c(1, 1)], c(keys[1], damaged), c(keys, keys[1]),
                   c(keys[1], "age1short"))) {
    store$backup$recipients <- bad
    expect_maintenance_error("recipients_invalid", back_up(store))
  }
  expect_length(list_backups(store$backup$dir)$name, 0)

  file <- file.path(normalizePath(local_dir()), "recipients")
  load <- function(lines) {
    writeLines(lines, file)
    Sys.chmod(file, "600")
    load_backup_config(c(SUPERSET_BACKUP_DIR = "/x", SUPERSET_BACKUP_RECIPIENTS_FILE = file))
  }
  expect_null(load(c("# one", keys[1], "", "# two", keys[2]))$problem)
  secret <- readLines(identities()$one)
  found <- load(secret)
  expect_match(found$problem, "private identity")
  expect_no_match(found$problem, "AGE-SECRET")
  expect_length(found$recipients, 0)
  for (bad in list(keys[1], keys[c(1, 1)], c(keys, keys), "x")) {
    expect_match(load(bad)$problem, "two different public keys")
  }
})

test_that("new keys serve new backups, and old backups stay as they are", {
  store <- local_vault()
  first <- back_up(store)
  hashes <- function() {
    files <- list.files(store$backup$dir, full.names = TRUE)
    stats::setNames(vapply(files, file_sha256, ""), basename(files))
  }
  before <- hashes()
  store$backup$recipients <- unname(identities()$keys[c("two", "other")])
  Sys.sleep(1.1)
  # Other keys in the settings are of no use before both of their identities have shown that they
  # open something, and the owner has confirmed it.
  expect_maintenance_error("recipients_unapproved", back_up(store))
  rotate <- function(names, code = NULL) {
    rotate_recipients(store$con, store$config, store$backup, repo_root, store$rules,
                      migrations_dir, unlist(identities()[names]), code)
  }
  for (wrong in list(c("one", "two"), c("two", "two"), "other")) {
    expect_maintenance_error("identity_differs", rotate(wrong))
  }
  plan <- rotate(c("two", "other"))
  expect_equal(plan$older_backups_need_the_old_identities, 1)
  expect_maintenance_error("recipients_unapproved", back_up(store))
  expect_maintenance_error("confirmation_differs", rotate(c("two", "other"), "0000000000000000"))
  done <- rotate(c("two", "other"), plan$confirmation)
  expect_equal(done$restore_tests, 2)
  expect_null(ledger_problem(store$con, store$backup$dir))
  second <- list(name = done$backup)
  # Only the description of the place has changed.
  kept <- setdiff(names(before), DESTINATION_FILE)
  expect_equal(hashes()[kept], before[kept])
  # The ledger was written again, for the new keys.
  expect_true("superset-ledger-00000002.age" %in% names(hashes()))
  expect_equal(tested_restore(store, second$name, identities()$other)$rows$raw_records, 0)
  expect_maintenance_error("decryption_failed", tested_restore(store, second$name))
  # An old backup opens with its own key, but its ledger needs one of the new ones. The identity
  # that is in both pairs opens everything.
  expect_equal(tested_restore(store, first$name, identities()$two)$rows$raw_records, 0)
})

test_that("a rotation that is interrupted can be repeated", {
  rotated <- function(step) {
    store <- filled_vault()
    back_up(store)
    store$backup$recipients <- unname(identities()$keys[c("two", "other")])
    rotate <- function(code = NULL) {
      rotate_recipients(store$con, store$config, store$backup, repo_root, store$rules,
                        migrations_dir, c(identities()$two, identities()$other), code)
    }
    Sys.sleep(1.1)
    code <- rotate()$confirmation
    count <- 0
    save <- write_private_json
    local({
      local_constant("write_private_json", function(...) {
        count <<- count + 1
        if (count == step) stop("stopped here")
        save(...)
      })
      if (is.finite(step)) expect_error(rotate(code)) else rotate(code)
    })
    if (is.finite(step)) {
      Sys.sleep(1.1)
      tryCatch(resume_now(store), maintenance_error = function(e) NULL)
      rotate(rotate()$confirmation)
      Sys.sleep(1.1)
      expect_true(back_up(store)$bytes > 0)
      expect_null(ledger_problem(store$con, store$backup$dir))
    }
    count
  }
  total <- rotated(Inf)
  expect_gt(total, 3)
  for (step in seq_len(total)) rotated(step)
})

test_that("another disk keeps the keys and the list, and an old backup does not bring old keys", {
  store <- filled_vault()
  old <- back_up(store)
  delete_now(store, deletion_items("activity id:41"))
  # The first disk broke. An empty folder on a new one takes its place.
  first <- store$backup$dir
  store$backup$dir <- normalizePath(local_dir())
  setup <- function() set_up_destination(store$con, store$config, store$backup, repo_root)
  keys <- store$backup$recipients
  store$backup$recipients <- unname(identities()$keys[c("two", "other")])
  expect_maintenance_error("recipients_unapproved", setup())
  store$backup$recipients <- keys
  setup()
  expect_equal(ledger_problem(store$con, store$backup$dir), "ledger_inconsistent")
  Sys.sleep(1.1)
  back_up(store)
  expect_null(ledger_problem(store$con, store$backup$dir))
  # Not with a list that somebody has changed.
  store$backup$dir <- normalizePath(local_dir())
  DBI::dbBegin(store$con)
  run_sql(store, "DELETE FROM meta_deletion_suppressions")
  expect_maintenance_error("ledger_inconsistent", setup())
  DBI::dbRollback(store$con)
  expect_length(list.files(store$backup$dir), 0)

  # Other keys, and then a backup from before them.
  other <- filled_vault()
  old <- back_up(other)
  other$backup$recipients <- unname(identities()$keys[c("two", "other")])
  rotate <- function(code = NULL) {
    rotate_recipients(other$con, other$config, other$backup, repo_root, other$rules,
                      migrations_dir, c(identities()$two, identities()$other), code)
  }
  Sys.sleep(1.1)
  rotate(rotate()$confirmation)
  activate_now(other, restore_plan(other, old$name, identities()$two)$confirmation)
  other <- reopened(other)
  Sys.sleep(1.1)
  expect_true(back_up(other)$bytes > 0)
})

test_that("a restoration approves no keys that the database does not know", {
  store <- filled_vault()
  about <- back_up(store)
  file <- file.path(store$backup$dir, DESTINATION_FILE)
  place <- jsonlite::fromJSON(file)
  foreign <- store$backup
  foreign$recipients <- unname(identities()$keys[c("one", "other")])
  forged <- utils::modifyList(place, list(recipients = recipients_pin(foreign)))
  known <- store$backup
  write_private_json(forged, file)
  store$backup <- foreign
  expect_maintenance_error("recipients_unapproved", restore_plan(store, about$name))
  # Also if it happens after the preview.
  store$backup <- known
  write_private_json(place, file)
  plan <- restore_plan(store, about$name)
  expect_null(plan$approved_keys)
  write_private_json(forged, file)
  expect_maintenance_error("recipients_unapproved", activate_now(store, plan$confirmation))
  write_private_json(place, file)

  # If the database is lost, the owner sees them, and they have to fit to the disk.
  file.rename(store$path, paste0(store$path, ".lost"))
  receipt <- receipt_of(store, 1)
  again <- function() restore_plan(store, about$name, receipt = receipt)
  plan <- again()
  expect_equal(plan$approved_keys, known$recipients)
  store$backup <- foreign
  expect_maintenance_error("recipients_unapproved", again())
  expect_maintenance_error("recipients_unapproved", activate_now(store, plan$confirmation))
  write_private_json(forged, file)
  expect_maintenance_error("restore_unprepared", activate_now(store, plan$confirmation))
  other <- again()
  expect_equal(other$approved_keys, foreign$recipients)
  expect_false(other$confirmation == plan$confirmation)
})

test_that("a failed encryption or a full disk publishes nothing", {
  store <- local_vault()
  before <- list.files(store$backup$dir, all.files = TRUE)
  local({
    local_constant("age_program", function(...) "/usr/bin/false")
    local_constant("recipient_usable", function(...) TRUE)
    expect_maintenance_error("encryption_failed", back_up(store))
  })
  local({
    local_constant("free_bytes", function(...) SPACE_RESERVE)
    expect_maintenance_error("space_low", back_up(store))
  })
  # What arrives on the disk is not what was sent.
  local({
    real <- sync_to_disk
    local_constant("sync_to_disk", function(paths) {
      for (path in paths[grepl("backup.*age$", paths)]) cat("x", file = path, append = TRUE)
      real(paths)
    })
    expect_maintenance_error("verification_failed", back_up(store))
  })
  expect_equal(count_rows(store, "meta_backups"), 0)
  expect_length(list.files(dirname(store$path), "[.]work-", all.files = TRUE), 0)
})

aged <- function(store, name, days) {
  file <- file.path(store$backup$dir, paste0(name, ".json"))
  about <- jsonlite::fromJSON(file)
  about$created_at <- format(Sys.time() - days * 86400, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
  write_private_json(about, file)
  run_sql(store, "UPDATE meta_backups SET created_at = '%s' WHERE backup_id = '%s'",
          about$created_at, about$backup_id)
}

test_that("old backups are removed only after a confirmation, and never the last good one", {
  store <- local_vault()
  made <- vapply(1:4, function(i) {
    Sys.sleep(1.05)
    back_up(store)$name
  }, "")
  act <- function(which, code) {
    remove_files(store$con, store$config, store$backup, repo_root, which, code)
  }
  look <- function(which) preview_removal(store$con, store$config, store$backup, repo_root, which)
  expect_maintenance_error("nothing_to_remove", look("expired"))
  for (i in 1:4) aged(store, made[i], 200 - i)
  # All are old. The newest stays.
  expect_setequal(look("expired")$files$name, made[1:3])
  # One that was tested, and one that is still needed, stay too.
  tested_restore(store, made[2])
  run_sql(store, "UPDATE meta_backups SET held_for = 'x' WHERE created_at =
                  (SELECT min(created_at) FROM meta_backups)")
  preview <- look("expired")
  expect_equal(preview$files$name, made[3])
  expect_maintenance_error("confirmation_differs", act("expired", "0000"))
  expect_equal(act("expired", preview$confirmation)$files, 1)
  expect_setequal(list_backups(store$backup$dir)$name, made[c(1, 2, 4)])
  expect_equal(sql(store, "SELECT count(removed_at) AS n FROM meta_backups")$n, 1)

  # If the newest is damaged, nothing that could replace it goes.
  file <- file.path(store$backup$dir, paste0(made[4], ".age"))
  bytes <- readBin(file, "raw", file.size(file))
  bytes[3000] <- xor(bytes[3000], as.raw(1))
  writeBin(bytes, file)
  run_sql(store, "UPDATE meta_backups SET held_for = NULL")
  found <- look("expired")
  expect_false(found$replacement %in% made[4])
})

test_that("backups with deleted data go at once if the owner wants it, after a new one exists", {
  store <- local_vault()
  ingest(store, "activity_list", json_list(list_activity("41"), list_activity("42")))
  normalize(store)
  old <- back_up(store)
  delete_now(store, deletion_items("activity id:41"))
  look <- function() {
    preview_removal(store$con, store$config, store$backup, repo_root, "affected")
  }
  expect_maintenance_error("no_replacement", look())
  Sys.sleep(1.1)
  new <- back_up(store)
  preview <- look()
  expect_equal(preview$files$name, old$name)
  expect_equal(preview$replacement, new$name)
  # A backup that a stage still needs is not taken away.
  run_sql(store, "UPDATE meta_backups SET held_for = 'x' WHERE backup_id = '%s'", old$backup_id)
  go <- function() {
    remove_files(store$con, store$config, store$backup, repo_root, "affected", preview$confirmation)
  }
  expect_maintenance_error("backup_held", go())
  run_sql(store, "UPDATE meta_backups SET held_for = NULL")
  go()
  expect_equal(list_backups(store$backup$dir)$name, new$name)
  expect_equal(tested_restore(store, new$name)$rows$raw_records, 1)
})

test_that("only unencrypted copies of this application count as left behind", {
  store <- local_vault()
  beside <- function(...) file.path(dirname(store$path), paste0(...))
  name <- basename(store$path)
  ours <- beside(name, ".replaced-20300101T000000Z", c("", "-wal"))
  dir.create(beside("migration-copies"))
  ours <- c(ours, beside("migration-copies/before-20300101T000000Z-ab12.sqlite"))
  others <- c(beside(name, ".replaced-mine"), beside("notes.sqlite"), beside(name, ".bak"),
              beside("migration-copies/readme.txt"))
  file.create(c(ours, others))
  file.symlink(others[2], beside(name, ".replaced-20300102T000000Z"))
  expect_setequal(basename(leftover_copies(store$path)), basename(ours))
  # They go only if there is an encrypted backup.
  look <- function() {
    preview_removal(store$con, store$config, store$backup, repo_root, "leftover")
  }
  expect_maintenance_error("no_replacement", look())
  back_up(store)
  remove_files(store$con, store$config, store$backup, repo_root, "leftover", look()$confirmation)
  expect_false(any(file.exists(ours)))
  expect_true(all(file.exists(others)))
})

test_that("an overdue backup or restore test shows", {
  store <- local_vault()
  expect_true(backup_status(store$con)$backup_overdue)
  expect_true(backup_status(store$con)$restore_test_overdue)
  made <- back_up(store)
  tested_restore(store, made$name)
  now <- Sys.time()
  state <- function(days) {
    found <- backup_status(store$con, now + days * 86400)
    unlist(found[c("backup_overdue", "restore_test_overdue")])
  }
  expect_equal(unname(state(0.9)), c(FALSE, FALSE))
  expect_equal(unname(state(1.1)), c(TRUE, FALSE))
  expect_equal(unname(state(32)), c(TRUE, TRUE))
})

test_that("a backup without its description counts as one that may have deleted data", {
  store <- filled_vault()
  old <- back_up(store)
  delete_now(store, deletion_items("activity id:41"))
  new <- back_up(store)
  for (name in c(old$name, new$name)) unlink(file.path(store$backup$dir, paste0(name, ".json")))
  # The database still knows that the new one was made afterwards.
  found <- affected_backups(store$con, store$backup$dir)
  expect_equal(found$name, old$name)
  expect_gt(found$bytes, 0)
  run_sql(store, "DELETE FROM meta_backups")
  expect_setequal(affected_backups(store$con, store$backup$dir)$name, c(old$name, new$name))
  last <- back_up(store)
  confirmation <- preview_removal(
    store$con, store$config, store$backup, repo_root, "affected"
  )$confirmation
  remove_files(store$con, store$config, store$backup, repo_root, "affected", confirmation)
  expect_equal(list_backups(store$backup$dir)$name, last$name)
})
