# The command of the owner.

local_admin <- function(env = parent.frame()) {
  s <- local_stage(env)
  s$admin <- function(..., permitted = character()) {
    result <- run_admin_command(
      c(...), function() s$use, migrations_dir, definitions_dir, permitted,
      clock = s$time$clock
    )
    s$printed <- c(s$printed, result$output, result$error)
    if (!is.null(result$output)) {
      result$value <- tryCatch(jsonlite::fromJSON(result$output), error = function(e) NULL)
    }
    result
  }
  s
}
private_file <- function(lines, env = parent.frame()) {
  file <- file.path(local_dir(env), "SECRETMARK-file")
  writeLines(lines, file)
  Sys.chmod(file, "600")
  file
}

test_that("arguments are exact, and a message never repeats one", {
  for (args in list(
    character(), "SECRETMARK", "--help", c("status", "SECRETMARK"), c("backup", "--SECRETMARK"),
    c("delete", "--confirm", "SECRETMARK"), "delete", c("delete", "--list"),
    c("delete", "--list", "--confirm", "x"), c("redact", "--force"), c("redact", "--yes"),
    c("redact", "--confirm", "a", "--confirm", "b"), c("check", "--minutes", "SECRETMARK"),
    c("check", "--minutes", "-5"), "activate-restore", "release-recovery",
    c("prepare-restore", "--backup", "SECRETMARK"), c("stage-report", "--stage")
  )) {
    result <- run_admin_command(args, function() stop("not reached"))
    expect_equal(result$status, 1L)
    expect_null(result$output)
    expect_no_match(result$error, "SECRETMARK")
  }
  help <- run_admin_command("help", function() stop("not reached"))
  expect_equal(help$status, 0L)
  # Every command is explained and does something.
  for (name in setdiff(names(ADMIN_COMMANDS), "help")) {
    expect_match(help$output, paste0("\n  ", name, "\\b"))
  }
  expect_setequal(c(names(ADMIN_ACTIONS), "help", "status", "prepare-restore", "activate-restore",
                    "continue-restore"), names(ADMIN_COMMANDS))
})

test_that("the owner goes through the whole life of a database, and no output has private data", {
  s <- local_admin()
  save_list(s, 0, id = "41", activityName = quoted("SECRETMARK"))
  save_list(s, 1, id = "42", activityName = quoted("SECRETMARK"))
  normalize(s)
  first <- s$admin("status")$value
  expect_true(first$backups$backup_overdue)
  expect_equal(s$admin("backup")$value$verified, TRUE)
  made <- s$admin("list-backups")$value$backups
  expect_true(made$sound)
  expect_false(made$restore_tested)
  tested <- s$admin("test-restore", "--backup", made$name, "--identity", identities()$one)
  expect_equal(tested$status, 0L)
  expect_true(s$admin("list-backups")$value$backups$restore_tested)
  expect_equal(s$admin("check", "--minutes", "1")$value$state, "complete")
  expect_equal(s$admin("check-quick")$value$state, "complete")

  list <- private_file("activity id:41")
  preview <- s$admin("delete", "--list", list)$value
  expect_equal(preview$counts$records, 1)
  expect_true(preview$irreversible)
  expect_equal(preview$backups_that_keep_it, 1)
  expect_equal(preview$next_ledger, 2)
  expect_equal(count_rows(s, "raw_records"), 2)
  refused <- s$admin("delete", "--list", list, "--confirm", "000000000000")
  expect_equal(refused$status, 1L)
  expect_equal(count_rows(s, "raw_records"), 2)
  expect_true(s$admin("delete", "--list", list, "--confirm", preview$confirmation)$value$done)
  expect_equal(count_rows(s, "raw_records"), 1)
  # A confirmation is used up.
  expect_equal(s$admin("delete", "--list", list, "--confirm", preview$confirmation)$status, 1L)
  expect_equal(s$admin("status")$value$backups$may_hold_deleted_data, 1)

  Sys.sleep(1.1)
  s$admin("backup")
  preview <- s$admin("purge-deleted")$value
  expect_equal(preview$files$name, made$name)
  expect_equal(s$admin("purge-deleted", "--confirm", preview$confirmation)$status, 0L)
  now <- s$admin("list-backups")$value$backups
  expect_equal(nrow(now), 1)
  plan <- s$admin("prepare-restore", "--backup", now$name, "--identity", identities()$two)$value
  expect_equal(s$admin("status")$value$restoration, "prepared_or_interrupted")
  expect_equal(s$admin("activate-restore", "--confirm", "000000000000")$status, 1L)
  # Nobody else may have it open.
  expect_match(s$admin("activate-restore", "--confirm", plan$confirmation)$error, "running")
  DBI::dbDisconnect(s$con)
  expect_true(s$admin("activate-restore", "--confirm", plan$confirmation)$value$restored)
  after <- s$admin("status")$value
  expect_equal(after$restoration, "none")
  expect_gt(after$unencrypted_copies, 0)
  preview <- s$admin("remove-leftovers")$value
  s$admin("remove-leftovers", "--confirm", preview$confirmation)
  expect_equal(s$admin("status")$value$unencrypted_copies, 0)
  expect_equal(s$admin("redact")$status, 1L)
  expect_equal(s$admin("resume")$status, 0L)
  for (text in s$printed) {
    expect_no_match(text, "SECRETMARK|AGE-SECRET|/private/|/var/|/Users/|superset-test")
  }
})

test_that("no stage can be authorized while the code allows none", {
  s <- local_admin()
  make_ready(s)
  request <- private_file(jsonlite::toJSON(stage_request("G1"), auto_unbox = TRUE))
  expect_length(LIVE_STAGES_PERMITTED, 0)
  expect_false(LIVE_SYNC_AUTHORIZED)
  preview <- s$admin("authorize-stage", "--request", request)$value
  expect_false(preview$can_be_authorized)
  expect_false(preview$ready$stage_permitted %||% preview$ready[[1]])
  code <- preview$confirmation %||% "000000000000"
  refused <- s$admin("authorize-stage", "--request", request, "--confirm", code)
  expect_equal(refused$status, 1L)
  expect_equal(count_rows(s, "meta_stage_authorizations"), 0)

  # With the change of the code that the owner has to approve, and only for this stage.
  preview <- s$admin("authorize-stage", "--request", request, permitted = "G1")$value
  expect_true(preview$can_be_authorized)
  expect_equal(count_rows(s, "meta_stage_authorizations"), 0)
  done <- s$admin("authorize-stage", "--request", request, "--confirm", preview$confirmation,
                  permitted = "G1")
  expect_equal(done$value$stage, "G1")
  expect_equal(s$admin("status")$value$stage$stage, "G1")
  expect_equal(s$admin("accept-stage", "--stage", "G1")$status, 1L)
  expect_equal(s$admin("end-stage")$value$ended, 1)
  expect_equal(s$admin("stage-report", "--stage", "G1")$status, 0L)
})

test_that("the real command works as a program and has no way around a preview", {
  store <- local_vault()
  run <- function(...) {
    processx::run(
      file.path(R.home("bin"), "Rscript"), c("superset_admin.R", ...), wd = backend_root,
      error_on_status = FALSE, env = c(
        "current", SUPERSET_ENV = "test", SUPERSET_DB_PATH = store$path,
        SUPERSET_BACKUP_DIR = store$backup$dir
      )
    )
  }
  help <- run("help")
  expect_equal(help$status, 0)
  expect_match(help$stdout, "Usage")
  bad <- run("redact", "--yes-SECRETMARK")
  expect_equal(bad$status, 1)
  expect_no_match(paste(bad$stdout, bad$stderr), "SECRETMARK")
  found <- run("status")
  expect_equal(found$status, 0)
  expect_equal(jsonlite::fromJSON(found$stdout)$backup_settings, "public_keys_missing")
  expect_equal(run("backup")$status, 1)
  expect_no_match(paste(found$stdout, found$stderr), dirname(store$path), fixed = TRUE)
})

test_that("an unexpected error shows nothing of itself", {
  s <- local_admin()
  for (name in c("create_backup", "check_everything", "preview_deletion", "backup_status")) {
    local({
      local_constant(name, function(...) stop("SECRETMARK in ", s$path))
      list <- private_file("activity id:41")
      for (args in list("backup", "check", c("delete", "--list", list), "status")) {
        result <- do.call(s$admin, as.list(args))
        expect_no_match(paste(result$output, result$error), "SECRETMARK|superset-test")
      }
    })
  }
})

test_that("every start says what is overdue, and only if there is something to lose", {
  s <- local_admin()
  expect_null(overdue_work(s$path))
  save_list(s, 0, id = "41")
  normalize(s)
  expect_equal(overdue_work(s$path), c("backup", "restore_test", "full_check"))
  make_ready(s)
  expect_null(overdue_work(s$path))
  suspend_database(s$path, "writes", "ledger_inconsistent")
  expect_equal(overdue_work(s$path), "suspended")
  suspend_database(s$path, "access", "structure_damaged")
  expect_equal(overdue_work(s$path), "suspended")
  expect_equal(overdue_work("/nonexistent/x"), "unknown")
})

test_that("an SQLite that is too old opens nothing", {
  s <- local_store()
  local_constant("sqlite_version", function() "3.37.2")
  expect_error(open_database(s$path), "too old", class = "superset_database_error")
})

# ---- Found by the independent review ---------------------------------------------------------

test_that("a lost ledger that a check has found is written again by a backup", {
  s <- local_admin()
  save_list(s, 0, id = "41")
  normalize(s)
  s$admin("backup")
  unlink(ledger_file(s$backup$dir, 1))
  found <- s$admin("check")
  # Findings are no success for a program that looks at the status.
  expect_equal(found$status, 1L)
  expect_equal(read_suspension(s$path)$reason, "ledger_inconsistent")
  expect_equal(s$admin("redact")$status, 1L)
  expect_equal(s$admin("backup")$status, 0L)
  expect_true(file.exists(ledger_file(s$backup$dir, 2)))
  expect_equal(s$admin("check")$status, 0L)
  expect_null(read_suspension(s$path))
})

test_that("a redaction that began while writing was stopped can be finished", {
  s <- local_admin()
  save_list(s, 0, id = "41", activityName = quoted("SECRETMARK"))
  normalize(s)
  s$admin("backup")
  rules <- rules_without("activity_list activityName", "activity_detail activityName")
  # As the program would be after the change of the policy.
  local_constant("load_rules", function(...) rules)
  expect_equal(s$admin("check")$status, 1L)
  expect_equal(read_suspension(s$path)$reason, "privacy_violated")
  preview <- s$admin("redact")$value
  local({
    local_constant("apply_directive", function(...) stop("interrupted"))
    expect_equal(s$admin("redact", "--confirm", preview$confirmation)$status, 1L)
  })
  expect_equal(s$admin("backup")$status, 1L)
  expect_equal(s$admin("resume")$value$cleanup, "complete")
  expect_equal(s$admin("check")$status, 0L)
  expect_null(read_suspension(s$path))
  expect_length(left_in_files(s, "SECRETMARK"), 0)
})

test_that("a database of the version before can be prepared for its upgrade with these commands", {
  store <- local_vault()
  dir <- local_dir()
  config <- test_config(dir)
  earlier <- file.path(dir, "earlier")
  dir.create(earlier)
  file.copy(read_migrations(migrations_dir)$path[1:5], earlier)
  initialize_database(config, earlier)
  with_database(config$db_path, function(con) {
    DBI::dbExecute(con, "UPDATE app_metadata SET value = 'development' WHERE key = 'environment'")
    DBI::dbExecute(con, "INSERT INTO meta_sources
                         VALUES (1, 'garmin', 'provider', '2030-01-01T00:00:00Z')")
    DBI::dbExecute(con, "INSERT INTO raw_records (source_id, operation, domain, identity_key)
                         VALUES (1, 'activity_list', 'activity', 'id:41')")
  })
  config$environment <- "development"
  local_constant("volume_facts", separate_volumes)
  backup <- list(dir = normalizePath(local_dir()), recipients = store$backup$recipients,
                 problem = NULL)
  upgrade <- function() initialize_database(config, migrations_dir, backup, repo_root)
  expect_maintenance_error("destination_missing", upgrade())
  use <- list(config = config, backup = backup, source_root = repo_root)
  admin <- function(...) {
    run_admin_command(c(...), function() use, migrations_dir, definitions_dir)
  }
  expect_match(admin("backup")$error, "not ready")
  expect_equal(admin("set-up-backups")$status, 0L)
  # Nothing else writes while the schema changes.
  release <- take_process_lock(paste0(config$db_path, ".sync-lock"))
  expect_maintenance_error("busy", upgrade())
  release()
  expect_equal(upgrade(), c("0006_real_data_readiness", "0007_recovery_evidence"))
  made <- list_backups(backup$dir)
  expect_equal(made$kind, "migration")

  # This backup is older than any ledger. It can be used at once, also if the database is lost.
  id <- identities()$one
  restore <- function(...) admin("prepare-restore", "--backup", made$name, "--identity", id, ...)
  expect_equal(admin("test-restore", "--backup", made$name, "--identity", id)$status, 0L)
  expect_equal(restore()$status, 0L)
  lost <- paste0(config$db_path, ".lost")
  file.rename(config$db_path, lost)
  expect_match(restore("--ledger", "1-0123456789abcdef")$error, MAINTENANCE_ERRORS$ledger_missing,
               fixed = TRUE)
  expect_equal(restore("--ledger", "0")$status, 0L)
  # A backup that does not say what it knew leaves that open.
  description <- file.path(backup$dir, "superset-backup-20300101T000000Z-00000000.age")
  writeLines("x", description)
  expect_match(restore("--ledger", "0")$error, MAINTENANCE_ERRORS$ledger_missing, fixed = TRUE)
  unlink(description)
  unlink(restore_folder(config$db_path), recursive = TRUE)
  file.rename(lost, config$db_path)

  # A lost ledger and a new version at once: the backup of the upgrade writes the ledger again.
  expect_equal(admin("backup")$status, 0L)
  unlink(ledger_file(backup$dir, 1))
  admin("check")
  expect_equal(read_suspension(config$db_path)$reason, "ledger_inconsistent")
  newer <- file.path(local_dir(), "migrations")
  dir.create(newer)
  file.copy(list.files(migrations_dir, full.names = TRUE), newer)
  writeLines("CREATE TABLE invented (a INTEGER) STRICT;", file.path(newer, "0008_invented.sql"))
  expect_equal(initialize_database(config, newer, backup, repo_root), "0008_invented")
  expect_equal(ledger_files(backup$dir), 2)
})

test_that("a deletion counts each backup, also one that lost its description", {
  s <- local_admin()
  save_list(s, 0, id = "41")
  normalize(s)
  made <- back_up(s)
  unlink(file.path(s$backup$dir, paste0(made$name, ".json")))
  list <- private_file("activity id:41")
  expect_equal(s$admin("delete", "--list", list)$value$backups_that_keep_it, 1)
})

test_that("a database that had backups before migration 0007 can be upgraded and restored", {
  # As M2.6 left it: a ledger, but neither the file beside the database nor the keys and the volume.
  config <- test_config(normalizePath(local_dir()))
  earlier <- local_dir()
  file.copy(read_migrations(migrations_dir)$path[1:6], earlier)
  initialize_database(config, earlier)
  backup <- list(dir = normalizePath(local_dir()), recipients = unname(identities()$keys[1:2]),
                 problem = NULL)
  with_database(config$db_path, function(con) {
    DBI::dbExecute(con, "UPDATE app_metadata SET value = 'development' WHERE key = 'environment'")
    DBI::dbExecute(con, "INSERT INTO meta_sources
                         VALUES (1, 'garmin', 'provider', '2030-01-01T00:00:00Z')")
    DBI::dbExecute(con, "INSERT INTO raw_records (source_id, operation, domain, identity_key)
                         VALUES (1, 'activity_list', 'activity', 'id:41')")
  })
  config$environment <- "development"
  local_constant("volume_facts", separate_volumes)
  name <- with_database(config$db_path, function(con) {
    set_up_destination(con, config, backup, repo_root)
    name <- create_backup(con, config, backup, repo_root)$name
    DBI::dbExecute(con, "DELETE FROM app_metadata
                         WHERE key IN ('backup_volume', 'backup_recipients')")
    name
  })
  unlink(anchor_file(config$db_path))
  place <- file.path(backup$dir, DESTINATION_FILE)
  write_private_json(jsonlite::fromJSON(place)[c("format", "id", "independence", "created_at")],
                     place)
  use <- list(config = config, backup = backup, source_root = repo_root)
  admin <- function(...) {
    found <- run_admin_command(c(...), function() use, migrations_dir, definitions_dir)
    expect_equal(found$status, 0L, info = paste(c(..1, found$error), collapse = " "))
    jsonlite::fromJSON(found$output)
  }
  upgrade <- function() initialize_database(config, migrations_dir, backup, repo_root)
  id <- identities()$one

  # If the database is lost before the upgrade, the disk is enough, with a receipt.
  lost <- paste0(config$db_path, ".lost")
  file.copy(config$db_path, lost)
  old_place <- readLines(place)
  unlink(paste0(config$db_path, c("", "-wal", "-shm")))
  sha256 <- file_sha256(ledger_file(backup$dir, 1))
  plan <- admin("prepare-restore", "--backup", name, "--identity", id, "--ledger",
                ledger_receipt(list(generation = 1, sha256 = sha256)))
  expect_equal(plan$approved_keys, backup$recipients)
  admin("activate-restore", "--confirm", plan$confirmation)
  Sys.sleep(1.1)
  admin("backup")

  # And the usual way.
  unlink(c(paste0(config$db_path, c("", "-wal", "-shm")), anchor_file(config$db_path),
           ledger_file(backup$dir, 2)))
  for (file in list.files(backup$dir, "^superset-backup-.*Z", full.names = TRUE)) {
    if (!startsWith(basename(file), name)) unlink(file)
  }
  file.rename(lost, config$db_path)
  Sys.chmod(config$db_path, "600")
  writeLines(old_place, place)
  expect_maintenance_error("destination_unset", upgrade())
  expect_equal(admin("set-up-backups")$approved_keys, backup$recipients)
  expect_maintenance_error("ledger_unproven", upgrade())
  code <- admin("verify-ledger", "--identity", id)$confirmation
  admin("verify-ledger", "--identity", id, "--confirm", code)
  Sys.sleep(1.1)
  expect_equal(upgrade(), "0007_recovery_evidence")
  Sys.sleep(1.1)
  expect_true(admin("backup")$verified)
})
