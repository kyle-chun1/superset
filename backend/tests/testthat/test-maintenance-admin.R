# The command of the owner.

local_admin <- function(env = parent.frame()) {
  s <- local_stage(env)
  s$admin <- function(..., permitted = character()) {
    result <- run_admin_command(
      c(...), function() s$use, migrations_dir, definitions_dir, permitted,
      now = s$time$wall, encrypted = s$encrypted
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
