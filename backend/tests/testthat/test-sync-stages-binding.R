# What the first stage may touch, and what the authorization of a stage depends on.

# ---- The first stage leaves everything else alone ---------------------------------------------

# Work of every kind that could be taken up, as an interrupted synchronization leaves it.
with_waiting_work <- function(env = parent.frame()) {
  s <- local_stage(env)
  s$provider$add(invented_activity(1, "2030-06-10 10:00:00"))
  s$run("full")
  s$time$pass(DAY)
  make_ready(s)
  run_sql(s, "UPDATE sync_work SET state = 'failed', reason = 'not_found' WHERE kind = 'detail'")
  run_sql(s, "INSERT INTO sync_work (source_id, kind, operation, identity_key, workload, period_end,
                                     state, created_at, updated_at)
              SELECT source_id, 'interpret', operation, identity_key, workload, period_end,
                     'pending', created_at, updated_at FROM sync_work WHERE kind = 'detail'")
  # Somebody was working on this and was killed.
  run_sql(s, "UPDATE sync_work SET state = 'running'
              WHERE work_id = (SELECT max(work_id) FROM sync_work WHERE kind = 'window')")
  run_sql(s, "INSERT INTO meta_ingestion_batches (source_id, operation, started_at,
                                                  last_progress_at, state)
              SELECT source_id, 'activity_list', '2030-06-01T00:00:00Z',
                     '2030-06-01T00:00:00Z', 'running'
              FROM meta_sources LIMIT 1")
  s
}
# Everything except the bookkeeping of the stage itself and of the check after it.
all_else <- function(s) {
  tables <- setdiff(
    DBI::dbListTables(s$con),
    c("sync_coordinator", "sync_requests", "sync_runs", "meta_stage_authorizations",
      "meta_integrity_checks")
  )
  vapply(tables, function(table) table_sha256(s$con, table), "")
}

test_that("the first stage asks for one token and touches nothing that waits", {
  s <- with_waiting_work()
  authorize(s, "G1")
  before <- all_else(s)
  asked <- s$provider$count()
  expect_equal(run_stage(s, "G1")[1:2], list(state = "finished", reason = NA_character_))
  expect_equal(all_else(s), before)
  made <- utils::tail(requests_table(s), s$provider$count() - asked)
  expect_equal(made$category, "token")
  expect_equal(authorization(s)$end_reason, "completed")
  # The stage is used up.
  expect_equal(run_stage(s, "G1")$reason, "stage_unauthorized")
  expect_equal(s$provider$count() - asked, 1)
  expect_equal(all_else(s), before)
})

test_that("the first stage takes nothing else along, also when it is refused or interrupted", {
  s <- with_waiting_work()
  authorize(s, "G1")
  before <- all_else(s)
  asked <- s$provider$count()
  for (extra in list(list(retry = TRUE), list(domains = "sleep"))) {
    result <- do.call(run_stage, c(list(s, "G1"), extra))
    expect_equal(result[1:2], list(state = "refused", reason = "stage_invalid"))
  }
  expect_equal(authorization(s)$executions, 0)
  # The key is refused. The one attempt counts.
  s$provider$answer <- function(request, number) respond("", 401L)
  result <- run_stage(s, "G1")
  expect_false(is.na(result$reason))
  expect_equal(s$provider$count() - asked, 1)
  expect_equal(authorization(s)$executions, 1)
  expect_equal(all_else(s), before)

  t <- with_waiting_work()
  authorize(t, "G1")
  before <- all_else(t)
  asked <- t$provider$count()
  t$provider$answer <- function(request, number) {
    garmin_abort("network_failure")
  }
  run_stage(t, "G1")
  expect_equal(t$provider$count() - asked, 1)
  expect_equal(nrow(sql(t, "SELECT 1 FROM sync_requests WHERE category = 'token'
                              AND run_id = (SELECT max(run_id) FROM sync_runs)")), 1)
  expect_equal(all_else(t), before)
})

test_that("the command refuses to combine the first stage with another attempt", {
  for (args in list(c("--stage", "G1", "--retry"), c("--retry", "--stage", "G1"))) {
    expect_error(parse_sync_arguments(args), "not possible with the stage G1")
  }
  expect_equal(parse_sync_arguments(c("--stage", "G2", "--retry"))$request$retry, TRUE)
})

# ---- The way back that an authorization rests on ----------------------------------------------

test_that("only tests of this very backup, with both identities, make a stage ready", {
  s <- local_stage()
  old <- back_up(s)
  for (name in c("one", "two")) tested_restore(s, old$name, identities()[[name]])
  Sys.sleep(1.1)
  made <- back_up(s, kind = "live_stage")
  check_everything(s$con, s$rules, s$backup$dir)
  request <- check_stage_request(stage_request("G1"), "2030-06-15")
  missing <- function() names(Filter(isFALSE, as.list(readiness(s, request))))
  expect_equal(missing(), "both_identities_tested")
  tested_restore(s, made$name, identities()$one)
  tested_restore(s, made$name, identities()$one)
  expect_equal(missing(), "both_identities_tested")
  tested_restore(s, made$name, identities()$two)
  expect_length(missing(), 0)
  for (change in c(
    "UPDATE meta_restore_tests SET recipient = 'unknown'",
    "UPDATE meta_restore_tests SET backup_sha256 = NULL",
    "UPDATE meta_restore_tests SET manifest_sha256 = replace(manifest_sha256, 'a', 'b')",
    "UPDATE meta_restore_tests SET ledger_sha256 = replace(ledger_sha256, 'a', 'b')"
  )) {
    DBI::dbBegin(s$con)
    run_sql(s, change)
    expect_null(recovery_evidence(s$con, s$use), info = change)
    DBI::dbRollback(s$con)
  }
  expect_false(is.null(recovery_evidence(s$con, s$use)))
})

test_that("an authorization is of no use once the backup, the keys, the ledger or a disk differ", {
  s <- local_stage()
  make_ready(s)
  authorize(s, "G1")
  asked <- s$provider$count()
  use <- s$use
  stays_closed <- function(reason = "stage_recovery_differs") {
    result <- run_stage(s, "G1")
    expect_equal(result[1:2], list(state = "refused", reason = reason))
    expect_equal(s$provider$count(), asked)
    expect_equal(authorization(s)$executions, 0)
  }
  name <- list_backups(s$backup$dir)$name[1]
  file <- file.path(s$backup$dir, paste0(name, ".age"))
  kept <- paste0(file, ".kept")
  # Another file with the same name, also if its description fits.
  file.rename(file, kept)
  stays_closed()
  file.copy(ledger_file(s$backup$dir, 1), file)
  stays_closed()
  unlink(file)
  file.rename(kept, file)

  s$use$backup$recipients <- unname(identities()$keys[c("two", "other")])
  stays_closed()
  s$use <- use
  for (changed in list(list(id = "another"), list(encrypted = NA), list(encrypted = FALSE))) {
    s$use$volume <- function(folder) utils::modifyList(encrypted_volume(folder), changed)
    stays_closed()
  }
  s$use <- use
  s$use$backup$dir <- file.path(local_dir(), "away")
  stays_closed("backup_disk_missing")
  s$use <- use
  # A test that disappeared, and an authorization from before this was recorded.
  for (change in c("DELETE FROM meta_restore_tests WHERE recipient = (
                      SELECT max(recipient) FROM meta_restore_tests)",
                   "UPDATE meta_stage_authorizations SET evidence = NULL",
                   "UPDATE meta_stage_authorizations SET evidence = '{\"backup_id\":\"x\"}'")) {
    copies <- lapply(c("meta_restore_tests", "meta_stage_authorizations"), function(table) {
      DBI::dbReadTable(s$con, table)
    })
    run_sql(s, "%s", change)
    stays_closed()
    DBI::dbExecute(s$con, "DELETE FROM meta_restore_tests")
    DBI::dbAppendTable(s$con, "meta_restore_tests", copies[[1]])
    DBI::dbExecute(s$con, "UPDATE meta_stage_authorizations SET evidence = ?",
                   params = list(copies[[2]]$evidence))
  }
  # A newer backup changes nothing. The one that was tested still has to be there, and is.
  Sys.sleep(1.1)
  back_up(s)
  expect_equal(run_stage(s, "G1")$state, "finished")
})

test_that("a new ledger after the authorization makes it useless", {
  s <- local_stage()
  save_list(s, 0, id = "41")
  make_ready(s)
  authorize(s, "G1")
  delete_now(s, deletion_items("activity id:41"))
  expect_equal(run_stage(s, "G1")[1:2], list(state = "refused", reason = "stage_recovery_differs"))
  expect_equal(s$provider$count(), 0)
})
