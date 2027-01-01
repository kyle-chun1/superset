# The stages of the first live use. The authorizations here are synthetic and made by the test.

test_that("this version permits no stage and no ordinary synchronization", {
  expect_identical(LIVE_STAGES_PERMITTED, character())
  expect_false(LIVE_SYNC_AUTHORIZED)
  s <- local_stage()
  make_ready(s)
  authorize(s, "G1")
  run <- function(args, ...) {
    run_sync_command(
      args, function() s$use, migrations_dir, definitions_dir, repo_root,
      send = s$provider$send, clock = s$time$clock, base = s$base, ...
    )
  }
  # An authorization alone is not enough.
  for (args in list(c("--stage", "G1"), "--live", c("--live", "--backfill"))) {
    refused <- run(args)
    expect_equal(refused$status, 1L)
    expect_match(refused$error, "not approved yet")
  }
  # A permitted stage permits neither another one nor an ordinary synchronization.
  expect_match(run("--live", live_stages = "G1")$error, "not approved yet")
  expect_match(run(c("--stage", "G2"), live_stages = "G1")$error, "not approved yet")
  expect_equal(s$provider$count(), 0)
  # And with both, it runs.
  result <- run(c("--stage", "G1"), live_stages = "G1")
  expect_equal(result$status, 0L)
  expect_equal(s$provider$count(), 1)
  expect_no_match(result$output, "PRIVATE|eyJ|synthetic-key")
})

test_that("G1 exchanges the key once and asks for nothing else", {
  s <- local_stage()
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
  make_ready(s)
  authorize(s, "G1")
  expect_equal(run_stage(s, "G1")[1:2], list(state = "finished", reason = NA_character_))
  expect_equal(s$provider$log$operation, "token_exchange")
  expect_accounted(s)
  expect_equal(authorization(s)$end_reason, "completed")
  expect_equal(count_rows(s, "raw_records"), 0)
  expect_equal(count_rows(s, "sync_work"), 0)
  # It is used up. Nothing goes on by itself.
  expect_equal(run_stage(s, "G1")[1:2], list(state = "refused", reason = "stage_unauthorized"))
  expect_equal(run_stage(s, "G2")[1:2], list(state = "refused", reason = "stage_unauthorized"))
  expect_equal(s$provider$count(), 1)
  report <- stage_report(s$con, "G1")
  expect_equal(report$used, list(requests = 1L, files = 0L, tokens = 1L))
  accept_stage(s$con, "G1")
  expect_false(is.na(authorization(s)$accepted_at))
  # The token is nowhere in the files of the database.
  files <- list.files(dirname(s$path), full.names = TRUE)
  found <- vapply(files[!dir.exists(files)], function(f) {
    length(grepRaw(fake_token(1), readBin(f, "raw", file.size(f)), fixed = TRUE)) > 0
  }, TRUE)
  expect_false(any(found))
})

test_that("a refused key ends the first stage, and nothing can go on until the owner acts", {
  s <- local_stage()
  make_ready(s)
  authorize(s, "G1")
  s$provider$answer <- function(request, number) respond("", 401L)
  expect_equal(run_stage(s, "G1")[1:2], list(state = "failed", reason = "authentication_failed"))
  expect_equal(s$provider$count(), 1)
  expect_equal(authorization(s)$end_reason, "authentication_failed")
  expect_maintenance_error("stage_not_finished", accept_stage(s$con, "G1"))
  request <- check_stage_request(stage_request("G1"), "2030-06-15")
  expect_false(readiness(s, request)[["provider_not_halted"]])
})

test_that("a stage reads only its days and its kinds of data", {
  s <- local_stage()
  for (day in c("2030-05-09", "2030-05-10", "2030-05-11", "2030-06-14")) {
    s$provider$add(invented_activity(as.integer(gsub("-", "", day)), paste(day, "12:00:00")))
  }
  s$provider$days[] <- list(c("2030-05-09", "2030-05-10", "2030-05-11", "2030-06-14"))
  # Work that waits from elsewhere stays where it is.
  s$own(function(sync) {
    add_window(sync, "daily_summary", c("2030-04-01", "2030-04-30"), "backfill")
    ingest_transaction(sync$con, function() {
      add_activity(sync, "activity_detail", "id:20300509", "backfill", "2030-05-09")
    })
  })
  make_ready(s)
  authorize(s, "G2", domains = list("activities", "recordings", "daily", "sleep"))
  result <- run_stage(s, "G2")
  expect_equal(result[1:2], list(state = "finished", reason = NA_character_))
  asked <- s$provider$log
  expect_setequal(asked$operation, c("token_exchange", "activity_list", "activity_detail",
                                     "activity_file", "daily_summary", "sleep_daily"))
  expect_true(all(c(asked$from, asked$to) %in% c(NA, "2030-05-10")))
  expect_true(all(grepl("/20300510$", c(
    s$provider$paths("activity_detail"), s$provider$paths("activity_file")
  ))))
  expect_equal(sql(s, "SELECT DISTINCT local_date AS d FROM sync_coverage")$d, "2030-05-10")
  expect_equal(sql(s, "SELECT local_date AS d FROM core_activities")$d, "2030-05-10")
  expect_equal(nrow(work_table(s, "state = 'pending'")), 2)
  expect_equal(authorization(s)$end_reason, "completed")
  # It is no success of the ordinary kind.
  expect_true(is.na(sync_state(s)$last_success_at))
  expect_sound_sync(s)

  # The next stage reads that day again and finds the same.
  accept_stage(s$con, "G2")
  revisions <- count_rows(s, "raw_record_revisions")
  s$time$pass(7200)
  make_ready(s)
  authorize(s, "G3", first_day = "2030-05-09", last_day = "2030-05-11", accept_earlier = FALSE)
  s$provider$log <- s$provider$log[0, ]
  expect_equal(run_stage(s, "G3")$state, "finished")
  expect_equal(sql(s, "SELECT count(*) AS n FROM core_activities")$n, 3)
  same <- sql(s, "SELECT count(*) AS n FROM raw_record_revisions v JOIN raw_records r
    USING (raw_record_id) WHERE r.identity_key IN ('id:20300510', 'date:2030-05-10')
      AND r.operation <> 'hrv_daily' AND r.operation <> 'weight'")$n
  expect_equal(same, revisions)
  expect_sound_sync(s)
})

test_that("the gate refuses what is outside of the stage, whatever the plan says", {
  s <- local_stage()
  s$provider$add(invented_activity(5, "2030-05-10 12:00:00"))
  s$provider$add(invented_activity(6, "2030-05-20 12:00:00"))
  s$run("backfill", domains = "activities")
  s$time$pass(DAY)
  make_ready(s)
  authorize(s, "G2", domains = list("activities", "daily"))
  ask <- function(work, request) {
    before <- s$provider$count()
    outcome <- with_coordinator(s$path, sync_settings(s$settings), "backfill", function(sync) {
      sync$rules <- s$rules
      ingest_transaction(sync$con, function() {
        item <- utils::modifyList(list(
          kind = "window", workload = "backfill", period_end = "2030-05-10"
        ), work)
        id <- add_work(sync, item, reopen = TRUE)
        sync$work <- as.list(db_query(sync$con, "SELECT * FROM sync_work WHERE work_id = ?", id))
        start_work(sync, sync$work)
      })
      request_gate(sync)(s$provider$send)(c(request, timeout = 30))
    }, s$time$clock, s$base, repo_root, "G2", s$use)
    # A violation ends the authorization, so each attempt needs a new one.
    DBI::dbExecute(s$con, "UPDATE meta_stage_authorizations SET ended_at = NULL, end_reason = NULL,
      executions = 0 WHERE created_at = (SELECT max(created_at) FROM meta_stage_authorizations)")
    s$time$pass(60)
    c(outcome$reason, s$provider$count() - before)
  }
  day <- function(operation, first, last, asked = c(first, last)) {
    ask(list(operation = operation, window_start = first, window_end = last), list(
      operation = operation, path = "/x", query = list(startDate = asked[1], endDate = asked[2])
    ))
  }
  one <- function(key, id = key, operation = "activity_detail") {
    ask(list(operation = operation, kind = "detail", identity_key = paste0("id:", key)), list(
      operation = operation, path = paste0("/activity-service/activity/", id)
    ))
  }
  refused <- c("stage_scope", 0)
  expect_equal(day("daily_summary", "2030-05-10", "2030-05-10"), c(NA, "1"))
  expect_equal(day("daily_summary", "2030-05-09", "2030-05-10"), refused)
  expect_equal(day("daily_summary", "2030-05-10", "2030-05-11"), refused)
  # The item is inside, but the request is not.
  expect_equal(day("daily_summary", "2030-05-10", "2030-05-10", c("2020-01-01", "2030-05-10")),
               refused)
  expect_equal(day("daily_summary", "2030-05-10", "2030-05-10", c("all", "2030-05-10")), refused)
  # A kind of data that was not authorized.
  expect_equal(day("sleep_daily", "2030-05-10", "2030-05-10"), refused)
  expect_equal(one(5), c(NA, "1"))
  expect_equal(one(6), refused)
  expect_equal(one(5, 6), refused)
  expect_equal(one(7), refused)
})

test_that("the numbers of a stage are exact, over all its executions", {
  s <- local_stage(run_requests = 5)
  for (i in 1:8) s$provider$add(invented_activity(i, sprintf("2030-05-10 %02d:00:00", 10 + i)))
  make_ready(s)
  authorize(s, "G2", max_requests = 9, max_files = 2)
  for (used in c(5, 9)) {
    result <- run_stage(s, "G2")
    expect_equal(result[1:2], list(state = "suspended", reason = "budget"))
    expect_equal(s$provider$count(), used)
    s$time$pass(7200)
  }
  expect_equal(s$provider$count(), 9)
  expect_lte(s$provider$count("activity_file"), 2)
  expect_equal(authorization(s)$end_reason, "used_up")
  expect_equal(run_stage(s, "G2")$reason, "stage_unauthorized")
  expect_equal(s$provider$count(), 9)
  expect_accounted(s)

  t <- local_stage()
  for (i in 1:5) t$provider$add(invented_activity(i, sprintf("2030-05-10 %02d:00:00", 10 + i)))
  make_ready(t)
  authorize(t, "G2", max_files = 2, domains = list("activities", "recordings"))
  for (i in 1:2) {
    run_stage(t, "G2")
    t$time$pass(7200)
  }
  expect_equal(t$provider$count("activity_file"), 2)
  expect_sound_sync(t)
})

test_that("an authorization fits only its time, its database and its version of the code", {
  s <- local_stage()
  make_ready(s)
  authorize(s, "G2", valid_hours = 1)
  refused <- function(reason) {
    expect_equal(run_stage(s, "G2")[1:2], list(state = "refused", reason = reason))
  }
  s$time$pass(-120)
  refused("stage_ended") # the clock was set back
  s$time$pass(120 + 3600)
  refused("stage_ended")
  s$time$pass(-3600)
  local({
    local_constant("code_fingerprint", function(...) strrep("b", 64))
    refused("stage_differs")
  })
  instance <- get_metadata(s$con, "instance")
  set_metadata(s$con, "instance", "another")
  refused("stage_differs")
  set_metadata(s$con, "instance", instance)
  expect_equal(s$provider$count(), 0)
  expect_equal(authorization(s)$executions, 0)

  # It ends also in the middle of an execution.
  s$provider$answer <- function(request, number) {
    if (number == 3) s$time$pass(100)
    NULL
  }
  s$time$pass(3600 - 60)
  expect_equal(run_stage(s, "G2")$reason, "stage_ended")
  expect_equal(s$provider$count(), 3)
  expect_equal(authorization(s)$end_reason, "stage_ended")
})

test_that("without a recent backup no execution of a stage begins", {
  s <- local_stage()
  make_ready(s)
  authorize(s, "G2")
  s$time$pass(25 * 3600)
  expect_equal(run_stage(s, "G2")$reason, "backup_overdue")
  expect_equal(s$provider$count(), 0)
})

test_that("a stage that could not read all of its days says so", {
  s <- local_stage()
  make_ready(s)
  authorize(s, "G3", first_day = "2030-05-09", last_day = "2030-05-11")
  answer_with(s, "sleep_daily", 503L)
  expect_equal(run_stage(s, "G3")[1:2], list(state = "finished", reason = "stage_days_unread"))
  expect_true(is.na(authorization(s)$ended_at))
  expect_equal(coverage(s, "daily_summary", "2030-05-10")$outcome, "complete")
  expect_equal(coverage(s, "sleep_daily", "2030-05-10")$outcome, "failed")
})

test_that("everything has to be in place before a stage can be authorized", {
  s <- local_stage()
  request <- check_stage_request(stage_request("G2"), "2030-06-15")
  before <- readiness(s, request)
  expect_equal(names(before)[!before], c(
    "previous_stage_accepted", "backup_for_stage", "both_identities_tested", "checks_complete"
  ))
  preview <- preview_stage(s$con, s$use, request, permitted = "G2", clock = s$time$clock)
  expect_maintenance_error("stage_not_ready", authorize_stage(
    s$con, s$use, request, preview$confirmation, s$time$clock, permitted = "G2"
  ))
  make_ready(s)
  accepted_stage(s, "G1")
  expect_true(all(readiness(s, request)))
  fails <- function(name, change, undo = function() NULL) {
    change()
    found <- readiness(s, request)
    undo()
    expect_equal(names(found)[!found], name)
  }
  use <- s$use
  back <- function() s$use <- use
  expect_false(readiness(s, request, permitted = "G1")[["stage_permitted_by_code"]])
  expect_false(readiness(s, request, permitted = character())[["stage_permitted_by_code"]])
  fails("settings_valid", function() s$use$sync$problem <- "x", back)
  fails("earliest_day_set", function() s$use$sync$settings$history_start <- NULL, back)
  fails("earliest_day_set", function() s$use$sync$settings$history_start <- "2030-05-11", back)
  fails("no_excluded_domain", function() s$use$sync$settings$excluded_domains <- "body", back)
  fails("garmin_set_up", function() s$use$garmin$enabled <- FALSE, back)
  fails("garmin_set_up", function() Sys.chmod(s$key_file, "644"),
        function() Sys.chmod(s$key_file, "600"))
  for (answer in list(NA, FALSE)) {
    unprotected <- function(place) {
      function() {
        s$use$volume <- function(folder) {
          found <- encrypted_volume(folder)
          if (identical(c(folder), place)) found$encrypted <- answer
          found
        }
      }
    }
    fails("database_disk_encrypted", unprotected(dirname(s$path)), back)
    fails("backup_disk_encrypted", unprotected(s$backup$dir), back)
  }
  fails("not_suspended", function() suspend_database(s$path, "writes", "references_broken"),
        function() lift_suspension(s$path, "references_broken"))
  halt <- function(reason) {
    DBI::dbExecute(s$con, "UPDATE sync_coordinator SET halted_reason = ?", params = list(reason))
  }
  fails("provider_not_halted", function() halt("recovery_unverified"), function() halt(NA))
  local({
    local_constant("isolation_works", function(...) FALSE)
    fails("decoder_isolated", function() NULL)
  })
  local({
    local_constant("free_bytes", function(...) 1e9)
    fails("enough_space", function() NULL)
  })
  # A backup that was damaged, or that something has happened after.
  file <- file.path(s$backup$dir, paste0(list_backups(s$backup$dir)$name[1], ".age"))
  hidden <- paste0(file, ".hidden")
  fails(c("backup_for_stage", "both_identities_tested"), function() file.rename(file, hidden),
        function() file.rename(hidden, file))
  s$run("local")
  s$time$pass(60)
  s$run("local")
  fails("backup_for_stage", function() NULL)
})

test_that("a request of the owner that is not exact is refused", {
  check <- function(...) check_stage_request(stage_request(...), "2030-06-15")
  expect_equal(check("G2")$operations, unlist(SYNC_DOMAINS, use.names = FALSE))
  expect_equal(check("G1")$operations, character())
  for (stage in names(STAGE_LIMITS)) expect_false(is.null(check(stage)), info = stage)
  refused <- list(
    list("G2", last_day = "2030-05-11"), list("G3", last_day = "2030-05-17"),
    list("G4", last_day = "2030-06-09"), list("G5", first_day = "2030-02-01"),
    list("G2", first_day = "2030-06-15", last_day = "2030-06-15"), # not over yet
    list("G2", first_day = "2030-05-32"), list("G3", first_day = "2030-05-11"),
    list("G2", max_requests = 51), list("G2", max_requests = 0), list("G2", max_requests = 1.5),
    list("G2", max_files = 11), list("G2", max_tokens = 3), list("G2", max_executions = 3),
    list("G2", valid_hours = 49), list("G2", domains = list()), list("G2", domains = list("x")),
    list("G2", domains = list("body", "body")), list("G2", garmin_terms_confirmed = FALSE),
    list("G2", garmin_terms_confirmed = NULL), list("G2", max_files = NULL),
    list("G2", another = 1), list("G1", first_day = "2030-05-10"), list("G1", max_requests = 2),
    list("G1", max_files = 1), list("G1", domains = list("daily"))
  )
  for (one in refused) {
    expect_null(do.call(check, one), info = paste(names(one), one, collapse = " "))
  }
  expect_null(check_stage_request(list(stage = "G7"), "2030-06-15"))
  expect_null(check_stage_request(list(), "2030-06-15"))
  # The file has to be private, and outside of the repository.
  file <- tempfile(fileext = ".json")
  on.exit(unlink(file))
  writeLines(jsonlite::toJSON(stage_request("G2"), auto_unbox = TRUE), file)
  Sys.chmod(file, "644")
  expect_null(read_stage_request(file, repo_root, "2030-06-15"))
  Sys.chmod(file, "600")
  expect_equal(read_stage_request(file, repo_root, "2030-06-15"), check("G2"))
})

test_that("a wrong confirmation or a changed request authorizes nothing", {
  s <- local_stage()
  make_ready(s)
  request <- check_stage_request(stage_request("G1"), "2030-06-15")
  other <- check_stage_request(stage_request("G1", valid_hours = 2), "2030-06-15")
  code <- preview_stage(s$con, s$use, request, permitted = "G1", clock = s$time$clock)$confirmation
  attempt <- function(request, code) {
    authorize_stage(s$con, s$use, request, code, s$time$clock, permitted = "G1")
  }
  expect_maintenance_error("confirmation_differs", attempt(other, code))
  expect_maintenance_error("confirmation_differs", attempt(request, "0123456789ab"))
  expect_maintenance_error("confirmation_differs", attempt(request, ""))
  expect_equal(count_rows(s, "meta_stage_authorizations"), 0)
  attempt(request, code)
  # A second one replaces the first, and the backup stays needed until the result is accepted.
  s$time$pass(1)
  attempt(request, code)
  expect_equal(sql(s, "SELECT end_reason FROM meta_stage_authorizations
                       ORDER BY created_at")$end_reason, c("replaced", NA))
  expect_equal(sql(s, "SELECT count(held_for) AS n FROM meta_backups")$n, 1)
})

test_that("a stored field that is not approved stops everything", {
  s <- local_stage()
  s$provider$days$daily_summary <- "2030-05-10"
  make_ready(s)
  authorize(s, "G2", domains = list("daily"))
  # A mistake in the filter that lets everything pass.
  local({
    local_constant("prepare_record", local({
      original <- prepare_record
      function(item, operation, rules) {
        record <- original(item, operation, rules)
        record$payload <- sub("^[{]", "{\"PRIVATE\":1,", record$payload)
        record$sha256 <- sha256_text(record$payload)
        record
      }
    }))
    expect_equal(run_stage(s, "G2")[1:2], list(state = "failed", reason = "stage_check_failed"))
  })
  expect_equal(authorization(s)$end_reason, "stage_check_failed")
  expect_equal(read_suspension(s$path)$reason, "privacy_violated")
  expect_equal(run_stage(s, "G2")$reason, "suspended")
  # The large check finds it too and does not lift the suspension.
  result <- check_everything(s$con, s$rules, s$backup$dir)
  expect_gt(result$findings$unapproved_fields, 0)
  expect_equal(read_suspension(s$path)$reason, "privacy_violated")
})

test_that("only the owner goes on after a restoration without a readable database", {
  s <- local_stage()
  halted <- function() sql(s, "SELECT halted_reason AS r FROM sync_coordinator")$r
  expect_maintenance_error("recovery_not_needed", release_recovery(s$con, s$time$wall))
  DBI::dbExecute(s$con, "UPDATE sync_coordinator SET halted_reason = 'recovery_unverified'")
  set_metadata(s$con, "restored_at", utc_text(s$time$wall))
  # Neither an execution nor "try again" helps, and waiting alone does not either.
  expect_equal(s$run()$reason, "recovery_unverified")
  s$time$pass(40 * DAY)
  expect_equal(s$run(retry = TRUE)$reason, "recovery_unverified")
  expect_equal(s$provider$count(), 0)
  expect_true(sync_state(s)$recovery_unverified)
  expect_false(sync_state(s)$credential_refused)
  expect_maintenance_error(
    "recovery_too_early", release_recovery(s$con, s$time$wall - 40 * DAY + 3600)
  )
  expect_equal(halted(), "recovery_unverified")
  release_recovery(s$con, s$time$wall)
  expect_true(is.na(halted()))
  expect_equal(s$run()$state, "finished")
})

# ---- Found by the independent review ---------------------------------------------------------

test_that("the older live checks are switched off before they read a setting", {
  opened <- 0
  open <- function(...) opened <<- opened + 1 # nolint: assignment_linter.
  list_file <- file.path(local_dir(), "list")
  writeLines("101", list_file)
  Sys.chmod(list_file, "600")
  for (result in list(
    run_garmin_check("--live", open), run_file_check(c("--live", "--activities", list_file), open)
  )) {
    expect_equal(result$status, 1L)
    expect_equal(result$error, LIVE_CHECKS_REFUSED)
  }
  expect_equal(opened, 0)
  expect_false(LIVE_CHECKS_PERMITTED)
})

test_that("nothing is downloaded where no file can be decoded, and the stage says so", {
  expect_identical(formals(synchronize)$check_decoder, quote(decoder_usable))
  s <- local_stage()
  for (i in 1:3) s$provider$add(invented_activity(i, sprintf("2030-05-10 %02d:00:00", 10 + i)))
  make_ready(s)
  authorize(s, "G2", domains = list("activities", "recordings"))
  # It worked at the start and then no longer.
  s$decode <- function(...) list(error = "isolation_unavailable")
  expect_equal(run_stage(s, "G2")[1:2], list(state = "finished", reason = "decoder_missing"))
  expect_equal(s$provider$count("activity_file"), 1)
  expect_equal(unique(work_table(s, "kind = 'recording'")$state), "pending")
  expect_true(is.na(authorization(s)$ended_at))
  s$time$pass(7200)
  s$decoder_available <- FALSE
  expect_equal(run_stage(s, "G2")[1:2], list(state = "finished", reason = "decoder_missing"))
  expect_equal(s$provider$count("activity_file"), 1)
  expect_equal(authorization(s)$end_reason, "used_up")
  expect_maintenance_error("stage_not_finished", accept_stage(s$con, "G2"))
})

test_that("what an execution that died has stored is looked at by the next one", {
  s <- local_stage()
  s$provider$days$daily_summary <- "2030-05-10"
  make_ready(s)
  authorize(s, "G2", domains = list("daily", "sleep"))
  local({
    local_constant("prepare_record", local({
      original <- prepare_record
      function(item, operation, rules) {
        record <- original(item, operation, rules)
        record$payload <- sub("^[{]", "{\"PRIVATE\":1,", record$payload)
        record$sha256 <- sha256_text(record$payload)
        record
      }
    }))
    local_constant("settle_stage", function(...) stop("killed"))
    expect_error(run_stage(s, "G2"), "killed")
  })
  expect_null(read_suspension(s$path))
  s$time$pass(7200)
  expect_equal(run_stage(s, "G2")[1:2], list(state = "failed", reason = "stage_check_failed"))
  expect_equal(read_suspension(s$path)$reason, "privacy_violated")
})

test_that("settings that changed after the authorization, and a widened row, are noticed", {
  s <- local_stage()
  make_ready(s)
  authorize(s, "G2", domains = list("daily", "sleep"))
  refused <- function() {
    expect_equal(run_stage(s, "G2")[1:2], list(state = "refused", reason = "stage_differs"))
  }
  settings <- s$settings
  s$settings$excluded_domains <- "sleep"
  refused()
  s$settings <- settings
  s$settings$history_start <- "2030-06-01"
  refused()
  s$settings <- settings
  for (change in c("max_requests = 51", "window_end = '2030-05-11'", "expires_at = expires_at + 60",
                   "max_files = 11", "max_tokens = 3")) {
    DBI::dbExecute(s$con, "SAVEPOINT here")
    DBI::dbExecute(s$con, paste("UPDATE meta_stage_authorizations SET", change,
                                "WHERE ended_at IS NULL"))
    row <- as.list(sql(s, "SELECT * FROM meta_stage_authorizations WHERE ended_at IS NULL"))
    row$operations <- jsonlite::fromJSON(row$operations)
    expect_false(stage_fits(sync_settings(s$settings), row), info = change)
    DBI::dbExecute(s$con, "ROLLBACK TO here")
    DBI::dbExecute(s$con, "RELEASE here")
  }
  expect_equal(s$provider$count(), 0)
  # Every execution needs a token.
  expect_null(check_stage_request(stage_request("G2", max_tokens = 1), "2030-06-15"))
})

test_that("a clock that is changed makes no authorization longer and forgets no request", {
  s <- local_stage(run_requests = 5)
  for (i in 1:8) s$provider$add(invented_activity(i, sprintf("2030-05-10 %02d:00:00", 10 + i)))
  make_ready(s)
  id <- authorize(s, "G2", max_requests = 6, valid_hours = 2)
  left <- function() authorization(s)$expires_at - s$time$wall
  run_stage(s, "G2")
  used <- s$provider$count()
  expect_equal(used, 5)
  before <- left()
  # Only the wall clock changes, by 40 days, and back.
  for (jump in c(40, -40) * DAY) {
    s$time$wall <- s$time$wall + jump
    s$run("local")
    expect_equal(left(), before, tolerance = 1e-6)
    expect_equal(stage_use(s$con, id)$requests, used)
  }
  s$time$pass(3600)
  s$time$wall <- s$time$wall - 3000
  s$run("local")
  s$time$pass(3700)
  expect_equal(run_stage(s, "G2")$reason, "stage_ended")
  expect_equal(s$provider$count(), used)
})

test_that("a stage that has shown nothing cannot be accepted", {
  s <- local_stage()
  make_ready(s)
  authorize(s, "G1")
  s$provider$answer <- function(request, number) respond("", 503L)
  expect_false(run_stage(s, "G1")$state == "finished")
  expect_equal(authorization(s)$end_reason, "used_up")
  expect_maintenance_error("stage_not_finished", accept_stage(s$con, "G1"))

  t <- local_stage()
  make_ready(t)
  authorize(t, "G2", domains = list("sleep"))
  answer_with(t, "sleep_daily", 503L)
  first <- run_stage(t, "G2")
  expect_false(is.na(first$reason))
  # What is left can be used.
  expect_true(is.na(authorization(t)$ended_at))
  t$provider$answer <- function(request, number) NULL
  t$time$pass(7200)
  expect_equal(run_stage(t, "G2")[1:2], list(state = "finished", reason = NA_character_))
  accept_stage(t$con, "G2")
})

test_that("more requests than authorized stop the database until it was checked", {
  s <- local_stage()
  make_ready(s)
  id <- authorize(s, "G2", domains = list("daily"))
  s$provider$answer <- function(request, number) {
    # As if the accounting had failed.
    if (number == 2) {
      run_sql(s, "
        WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 60)
        INSERT INTO sync_requests (run_id, category, operation, workload, dispatched_at, counted_at,
                                   outcome)
        SELECT (SELECT max(run_id) FROM sync_runs), 'json', 'daily_summary', 'backfill',
               '2030-06-15T00:00:00Z', 0, 'ok' FROM n")
    }
    NULL
  }
  expect_equal(run_stage(s, "G2")[1:2], list(state = "failed", reason = "stage_check_failed"))
  expect_equal(read_suspension(s$path)[c("scope", "reason")],
               list(scope = "writes", reason = "limit_exceeded"))
  check_everything(s$con, s$rules, s$backup$dir)
  expect_null(read_suspension(s$path))
  expect_equal(run_stage(s, "G2")$reason, "stage_unauthorized")
})

test_that("a run for some kinds of data does not stand for one of everything", {
  s <- local_sync()
  due <- function() sync_is_due(s$con, s$time$wall)
  s$run("full", domains = "sleep")
  expect_true(due())
  s$run("full")
  expect_false(due())
})

test_that("a recording that contradicts its activity does not block a stage", {
  s <- local_stage()
  s$provider$add(invented_activity(1, "2030-05-10 11:00:00"))
  other <- invented_activity(2, "2030-05-10 13:00:00")
  s$provider$add(utils::modifyList(other, list(file_start = other$start + 6 * 3600)))
  make_ready(s)
  authorize(s, "G2", domains = list("activities", "recordings"))
  expect_equal(run_stage(s, "G2")[1:2], list(state = "finished", reason = NA_character_))
  # Both forms of it were looked at again, and nothing waits.
  expect_gt(nrow(work_table(s, "workload = 'reconciliation'")), 0)
  expect_equal(nrow(work_table(s, "state = 'pending'")), 0)
  expect_equal(authorization(s)$end_reason, "completed")
  accept_stage(s$con, "G2")
})

test_that("a stage takes up nothing again that does not follow from it", {
  s <- local_stage()
  s$provider$add(invented_activity(1, "2030-05-10 11:00:00"))
  s$provider$add(invented_activity(2, "2030-03-10 11:00:00"))
  s$run("full")
  s$time$pass(200 * DAY)
  make_ready(s)
  authorize(s, "G2")
  before <- s$provider$count()
  expect_equal(run_stage(s, "G2")$state, "finished")
  expect_equal(nrow(work_table(s, "workload = 'reconciliation' AND state = 'pending'")), 0)
  sent <- utils::tail(s$provider$log, s$provider$count() - before)
  expect_false("activity_detail" %in% sent$operation && any(grepl("/2$", sent$path)))
  expect_true(all(is.na(sent$from) | sent$from == "2030-05-10"))
})

test_that("what the provider refuses for good can be accepted, and the report names it", {
  s <- local_stage()
  s$provider$days$sleep_daily <- "2030-05-10"
  make_ready(s)
  authorize(s, "G2", domains = list("sleep", "hrv"))
  answer_with(s, "hrv_daily", 403L)
  expect_equal(run_stage(s, "G2")[1:2], list(state = "finished", reason = "provider_refused"))
  expect_equal(authorization(s)$end_reason, "provider_refused")
  days <- stage_report(s$con, "G2")$days
  expect_equal(days$asked, c(1, 1))
  expect_equal(days$unread[match(c("sleep_daily", "hrv_daily"), days$operation)], c(0, 1))
  expect_equal(days$refused[match(c("sleep_daily", "hrv_daily"), days$operation)], c(0, 1))
  accept_stage(s$con, "G2")

  # If everything was refused, the stage has shown nothing.
  t <- local_stage()
  make_ready(t)
  authorize(t, "G2", domains = list("hrv"), max_executions = 1)
  answer_with(t, "hrv_daily", 403L)
  run_stage(t, "G2")
  expect_equal(authorization(t)$end_reason, "used_up")
  expect_maintenance_error("stage_not_finished", accept_stage(t$con, "G2"))
})

test_that("the time of an authorization is exact, whatever the clock did before or does after", {
  # The clock was changed before, and nobody has read it since.
  s <- local_stage()
  make_ready(s)
  s$run("local")
  s$time$pass(1)
  make_ready(s)
  s$time$wall <- s$time$wall + 20 * 3600
  authorize(s, "G1", valid_hours = 1)
  s$run("local")
  expect_equal(authorization(s)$expires_at - s$time$wall, 3600, tolerance = 1e-6)

  # With all the hours that are allowed, an ordinary correction changes nothing.
  t <- local_stage()
  make_ready(t)
  authorize(t, "G1")
  for (jump in c(10, -25.5, 300)) {
    t$time$wall <- t$time$wall + jump
    t$run("local")
  }
  expect_equal(authorization(t)$expires_at - t$time$wall, 24 * 3600, tolerance = 1e-6)
  expect_equal(run_stage(t, "G1")$state, "finished")

  # The first use: no reading exists before the authorization.
  u <- local_stage()
  make_ready(u)
  expect_true(is.na(sql(u, "SELECT clock_boot FROM sync_coordinator")$clock_boot))
  authorize(u, "G1", valid_hours = 2)
  u$time$wall <- u$time$wall - 3 * 3600
  u$time$pass(3 * 3600)
  expect_equal(run_stage(u, "G1")$reason, "stage_ended")
})

test_that("an authorization that nobody used ends, and acceptance frees all backups", {
  s <- local_stage()
  make_ready(s)
  authorize(s, "G1", valid_hours = 1)
  s$time$pass(2 * 3600)
  s$run("local")
  expect_equal(authorization(s)$end_reason, "expired")
  make_ready(s)
  s$time$pass(1)
  authorize(s, "G1")
  expect_equal(sql(s, "SELECT count(held_for) AS n FROM meta_backups")$n, 2)
  run_stage(s, "G1")
  accept_stage(s$con, "G1")
  expect_equal(sql(s, "SELECT count(held_for) AS n FROM meta_backups")$n, 0)
})

test_that("files that are refused again and again end a stage, and the report counts them", {
  for (number in c(1, 9, 12)) {
    s <- local_stage()
    for (i in seq_len(number)) {
      s$provider$add(invented_activity(i, sprintf("2030-05-10 %02d:00:00", 5 + i)))
    }
    make_ready(s)
    authorize(s, "G4", domains = list("activities", "recordings"))
    answer_with(s, "activity_file", 403L)
    for (execution in 1:4) {
      if (!is.na(authorization(s)$ended_at)) break
      run_stage(s, "G4")
      s$time$pass(2 * 3600)
    }
    expect_equal(s$provider$count("activity_file"), min(number, 9))
    expect_equal(authorization(s)$end_reason, if (number < 9) "completed" else "provider_refused")
    failed <- stage_report(s$con, "G4")$failed_activities
    expect_equal(failed$n[failed$operation == "original_file"], min(number, 9))
    accept_stage(s$con, "G4")
  }
})

test_that("a day that does not exist and a kind refused in part can be accepted", {
  s <- local_stage()
  make_ready(s)
  authorize(s, "G2", domains = list("sleep", "hrv"))
  answer_with(s, "hrv_daily", 404L)
  run_stage(s, "G2")
  expect_equal(authorization(s)$end_reason, "provider_refused")

  t <- local_stage()
  make_ready(t)
  authorize(t, "G5", domains = list("sleep"), first_day = "2030-02-10")
  answer_with(t, "sleep_daily", 400L, function(request) first_day(request) < "2030-03-01")
  run_stage(t, "G5")
  expect_equal(authorization(t)$end_reason, "provider_refused")
  days <- stage_report(t$con, "G5")$days
  expect_equal(days$unread, days$refused)
  expect_gt(days$unread, 0)
  expect_lt(days$unread, days$asked)
})

test_that("files that the owner has left out do not wait for a decoder", {
  s <- local_sync(settings = list(history_start = "2030-06-10"))
  s$provider$add(invented_activity(1, "2030-06-14 11:00:00"))
  s$decoder_available <- FALSE
  expect_equal(s$run("full")$reason, "decoder_missing")
  s$settings$excluded_domains <- "recordings"
  expect_true(is.na(s$run("full")$reason))
})
