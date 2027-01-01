# A synthetic synchronization with everything in place that a stage of the first live use needs.
# Nothing here can reach the provider: the database is a test database, for which the client has no
# network, and the authorizations fit only this one.

local_stage <- function(env = parent.frame(), history_start = "2030-01-01", ...) {
  store <- local_vault(env)
  s <- local_sync(env, settings = list(history_start = history_start, ...), store = store)
  s$use <- list(
    config = store$config, backup = store$backup, garmin = garmin_settings(s$key_file),
    sync = list(settings = sync_settings(s$settings), problem = NULL), source_root = repo_root,
    volume = encrypted_volume
  )
  s
}

encrypted_volume <- function(folder) {
  list(id = "synthetic", disks = "synthetic", encrypted = TRUE)
}

# What the owner does before asking for a stage.
make_ready <- function(s) {
  made <- back_up(s, kind = "live_stage")
  for (name in c("one", "two")) {
    test_restore(s$con, s$config, s$backup, repo_root, s$rules, migrations_dir,
                 identities()[[name]], made$name)
  }
  check_everything(s$con, s$rules, s$backup$dir)
}

stage_request <- function(stage, ...) {
  limit <- STAGE_LIMITS[[stage]]
  request <- list(
    stage = stage, max_requests = limit$requests, max_files = limit$files,
    max_tokens = limit$tokens, max_executions = limit$executions, valid_hours = limit$hours,
    garmin_terms_confirmed = TRUE
  )
  if (stage != "G1") {
    request <- c(request, list(
      first_day = "2030-05-10", last_day = "2030-05-10", domains = as.list(names(SYNC_DOMAINS))
    ))
  }
  given <- list(...)
  request[names(given)] <- given
  request
}

readiness <- function(s, request, permitted = request$stage) {
  stage_readiness(s$con, s$use, request, permitted, s$time$clock)
}

# Authorize as the owner would, with the code from the preview.
authorize <- function(s, stage, ..., accept_earlier = TRUE) {
  request <- check_stage_request(stage_request(stage, ...), "2030-06-15")
  testthat::expect_false(is.null(request))
  earlier <- utils::head(names(STAGE_LIMITS), match(stage, names(STAGE_LIMITS)) - 1)
  if (accept_earlier) for (one in earlier) accepted_stage(s, one)
  preview <- preview_stage(
    s$con, s$use, request, permitted = stage, clock = s$time$clock
  )
  authorize_stage(
    s$con, s$use, request, preview$confirmation, s$time$clock, permitted = stage
  )
}

# A row as an accepted earlier stage leaves it.
accepted_stage <- function(s, stage) {
  DBI::dbExecute(s$con, "
    INSERT INTO meta_stage_authorizations
      (authorization_id, stage, instance, code_sha256, window_start, window_end, operations,
       max_requests, max_files, max_tokens, max_executions, created_at, began_at, expires_at,
       ended_at, end_reason, accepted_at, first_revision_id)
    VALUES (?, ?, 'earlier', ?, ?, ?, '[]', 1, 0, 1, 1, ?, 0, 0, ?, 'completed', ?, 1)",
    params = list(
      random_id(), stage, strrep("a", 64), if (stage == "G1") NA else "2030-01-01",
      if (stage == "G1") NA else "2030-01-01", "2030-01-02T00:00:00Z", "2030-01-02T00:00:00Z",
      "2030-01-02T00:00:00Z"
    )
  )
}

run_stage <- function(s, stage, ...) {
  s$run(if (stage == "G1") "incremental" else "backfill", stage = stage, ...)
}
authorization <- function(s) {
  as.list(sql(s, "SELECT * FROM meta_stage_authorizations ORDER BY created_at DESC LIMIT 1"))
}
