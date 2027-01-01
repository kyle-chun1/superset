# The stages of the first live use. A stage reads exactly what the owner has authorized, and two
# things have to agree before it runs:
#
# - this version of the code permits the stage (LIVE_STAGES_PERMITTED), and
# - the database holds an authorization that the owner has made with superset_admin.R. It names the
#   days, the kinds of data, the numbers of requests and the end, and it fits only this database
#   and exactly this version of the code.
#
# The gate checks every single request against it. An authorization is a safeguard against mistakes
# of this application. It does not prove that somebody agreed.

# Stages that this version may run. None, until the owner approves one. Permitting a stage does
# not permit an ordinary synchronization: that is LIVE_SYNC_AUTHORIZED.
LIVE_STAGES_PERMITTED <- character()

# The most that one authorization can allow in all its executions. The limits for an execution, an
# hour and a day hold as well.
STAGE_LIMITS <- list(
  G1 = list(days = 0, requests = 1, files = 0, tokens = 1, executions = 1, hours = 24),
  G2 = list(days = 1, requests = 50, files = 10, tokens = 2, executions = 2, hours = 48),
  G3 = list(days = 7, requests = 150, files = 30, tokens = 4, executions = 4, hours = 72),
  G4 = list(days = 30, requests = 500, files = 100, tokens = 8, executions = 8, hours = 168),
  G5 = list(days = 90, requests = 1500, files = 300, tokens = 24, executions = 24, hours = 336),
  # The log of requests is kept for 30 days, so an authorization cannot last longer.
  G6 = list(days = Inf, requests = 7500, files = 1500, tokens = 120, executions = 120, hours = 720)
)
STAGE_BACKUP_HOURS <- 24
STAGE_FREE_BYTES <- 10 * 1024^3

# ---- The request of the owner --------------------------------------------------------------

STAGE_FIELDS <- c(
  "stage", "first_day", "last_day", "domains", "max_requests", "max_files", "max_tokens",
  "max_executions", "valid_hours", "garmin_terms_confirmed"
)

# The owner's private file, checked. It is an object with the names above. Returns NULL if anything
# is missing, unknown or beyond the limits of the stage: there are no silent defaults here.
read_stage_request <- function(path, source_root, today) {
  if (!is.null(private_file_problem(path, source_root, 16384))) {
    return(NULL)
  }
  given <- tryCatch(
    jsonlite::parse_json(paste(readLines(path, warn = FALSE), collapse = "\n")),
    error = function(e) NULL
  )
  check_stage_request(given, today)
}

check_stage_request <- function(given, today) {
  if (!is.list(given) || is.null(names(given)) || anyDuplicated(names(given)) ||
        length(given$stage) != 1 || !given$stage %in% names(STAGE_LIMITS)) {
    return(NULL)
  }
  token_only <- given$stage == "G1"
  wanted <- setdiff(STAGE_FIELDS, if (token_only) c("first_day", "last_day", "domains"))
  if (!setequal(names(given), wanted) || !isTRUE(given$garmin_terms_confirmed)) {
    return(NULL)
  }
  limit <- STAGE_LIMITS[[given$stage]]
  within <- function(name, most, least = 1) {
    is_count(given[[name]]) && given[[name]] >= least && given[[name]] <= most
  }
  sound <- within("max_requests", limit$requests) && within("max_files", limit$files, 0) &&
    within("max_tokens", limit$tokens) && within("max_executions", limit$executions) &&
    within("valid_hours", limit$hours) &&
    # Every execution needs a token of its own.
    given$max_executions <= given$max_tokens
  if (!sound) {
    return(NULL)
  }
  domains <- as.character(unlist(given$domains))
  if (!token_only) {
    days <- list(given$first_day, given$last_day)
    if (!all(vapply(days, is_calendar_date, TRUE)) || given$first_day > given$last_day ||
          # Only days that are over.
          given$last_day >= today || length(domains) == 0 || anyDuplicated(domains) ||
          !all(domains %in% names(SYNC_DOMAINS)) ||
          as.numeric(as.Date(given$last_day) - as.Date(given$first_day)) + 1 > limit$days) {
      return(NULL)
    }
  }
  list(
    stage = given$stage, window_start = if (token_only) NA_character_ else given$first_day,
    window_end = if (token_only) NA_character_ else given$last_day, domains = domains,
    operations = as.character(unlist(SYNC_DOMAINS[domains], use.names = FALSE)),
    max_requests = given$max_requests, max_files = given$max_files,
    max_tokens = given$max_tokens, max_executions = given$max_executions,
    valid_hours = given$valid_hours
  )
}

# ---- Readiness -----------------------------------------------------------------------------

# One TRUE or FALSE for each condition. Everything must hold. `use` is list(config, backup, garmin,
# sync, source_root). Nothing here reads the key or contacts anybody.
stage_readiness <- function(con, use, request, permitted = LIVE_STAGES_PERMITTED,
                            clock = sync_clock()) {
  now <- clock$now()
  path <- use$config$db_path
  files <- "original_file" %in% request$operations
  dir <- tryCatch(
    open_destination(con, use$config, use$backup, use$source_root),
    maintenance_error = function(e) NULL
  )
  owner <- db_query(con, "SELECT halted_reason, cooldown_until FROM sync_coordinator")
  integrity <- integrity_status(con, as.POSIXct(now, origin = "1970-01-01"))
  earliest <- use$sync$settings$history_start
  before <- match(request$stage, names(STAGE_LIMITS)) - 1L
  checks <- list(
    stage_permitted_by_code = request$stage %in% permitted,
    previous_stage_accepted = before == 0 || nrow(db_query(
      con, "SELECT 1 FROM meta_stage_authorizations WHERE stage = ? AND accepted_at IS NOT NULL",
      names(STAGE_LIMITS)[before]
    )) > 0,
    settings_valid = is.null(use$sync$problem),
    earliest_day_set = request$stage == "G1" || !is.null(earliest) &&
      earliest <= request$window_start,
    no_excluded_domain = !any(request$domains %in% use$sync$settings$excluded_domains),
    garmin_set_up = garmin_status(use$garmin, use$source_root)$status == "live_unverified",
    not_suspended = is.null(read_suspension(path)),
    no_open_deletion = nrow(open_deletions(con)) == 0,
    ledger_saved = !is.null(dir) && is.null(ledger_problem(con, dir)),
    keys_approved = !is.null(dir) && keys_approved(con, use$backup, dir),
    backup_for_stage = !is.null(dir) && has_stage_backup(con, dir, now),
    # Of this backup, and with everything that belongs to it.
    both_identities_tested = !is.null(recovery_evidence(con, use)),
    checks_complete = !integrity$full_overdue && !integrity$content_overdue,
    decoder_isolated = !files || isolation_works(file.path(use$source_root, "backend", "decoder")),
    database_disk_encrypted = is_encrypted(use, dirname(path)),
    backup_disk_encrypted = is_encrypted(use, dir),
    enough_space = free_bytes(dirname(path)) >= STAGE_FREE_BYTES,
    provider_not_halted = is.na(owner$halted_reason),
    no_pause = is.na(owner$cooldown_until) || owner$cooldown_until <= now
  )
  vapply(checks, isTRUE, TRUE)
}

keys_approved <- function(con, backup, dir) {
  tryCatch(
    {
      check_recipients(con, backup, dir)
      TRUE
    },
    maintenance_error = function(e) FALSE, superset_config_error = function(e) FALSE
  )
}

# A whole backup for a live stage, not old, and with nothing changed by a synchronization, deletion
# or redaction since.
has_stage_backup <- function(con, dir, now) {
  last <- stage_backup_row(con)
  changed <- db_query(con, "SELECT max(coalesce(finished_at, started_at)) AS at FROM sync_runs")$at
  nrow(last) == 1 && is_stage_backup_intact(con, dir, last) &&
    seconds_since(last$created_at, now) < STAGE_BACKUP_HOURS * 3600 &&
    (is.na(changed) || changed <= last$created_at)
}

# The newest one for a stage, or a certain one.
stage_backup_row <- function(con, id = NA_character_) {
  db_query(con, "
    SELECT * FROM meta_backups
    WHERE kind = 'live_stage' AND removed_at IS NULL AND (?1 IS NULL OR backup_id = ?1)
    ORDER BY created_at DESC, backup_id DESC LIMIT 1", id)
}

# The same file as when it was made, and with the present ledger.
is_stage_backup_intact <- function(con, dir, row) {
  found <- list_backups(dir)
  found <- found[found$backup_id %in% row$backup_id, ]
  head <- ledger_head(con)
  nrow(found) == 1 &&
    backup_intact(dir, list(name = found$name, sha256 = row$sha256, bytes = row$bytes)) &&
    row$ledger_generation == head$generation && identical(row$ledger_sha256, head$sha256)
}

# What shows that the state before a stage can be brought back: this backup, opened completely with
# each of the two approved identities, with this ledger, on these disks. Any change gives another
# text, and anything that is missing gives NULL. Nobody needs an identity to work it out again.
# `id` is a certain backup, or else the newest one for a stage.
recovery_evidence <- function(con, use, id = NA_character_) {
  tryCatch(
    {
      dir <- open_destination(con, use$config, use$backup, use$source_root)
      check_recipients(con, use$backup, dir)
      row <- stage_backup_row(con, id)
      keys <- sort(recipient_id_all(use$backup$recipients), method = "radix")
      sound <- nrow(row) == 1 && is.null(ledger_problem(con, dir)) &&
        is_stage_backup_intact(con, dir, row) && !is.na(row$manifest_sha256) &&
        identical(row$recipients, paste(keys, collapse = ","))
      tests <- if (sound) vapply(keys, function(key) tested_backup(con, row, key), TRUE)
      volumes <- lapply(c(dirname(use$config$db_path), dir), volume_of(use))
      if (sound && all(tests)) {
        as.character(jsonlite::toJSON(list(
          backup_id = row$backup_id, backup_sha256 = row$sha256,
          manifest_sha256 = row$manifest_sha256, ledger_generation = row$ledger_generation,
          ledger_sha256 = row$ledger_sha256, recipients = recipients_pin(use$backup),
          directives = directives_state(con)$directives,
          destination = get_metadata(con, "backup_destination"),
          volumes = vapply(volumes, `[[`, "", "id"),
          encrypted = vapply(volumes, function(one) isTRUE(one$encrypted), TRUE)
        ), auto_unbox = TRUE, digits = NA))
      }
    },
    maintenance_error = function(e) NULL, superset_config_error = function(e) NULL
  )
}

# Was exactly this file opened with the identity of this key, and then restored with this ledger?
tested_backup <- function(con, row, key) {
  nrow(db_query(
    con, "SELECT 1 FROM meta_restore_tests
          WHERE backup_id = ? AND backup_sha256 = ? AND manifest_sha256 = ? AND ledger_sha256 = ?
            AND recipient = ? LIMIT 1",
    row$backup_id, row$sha256, row$manifest_sha256, row$ledger_sha256, key
  )) == 1
}

# Tests replace what the system says about a disk.
volume_of <- function(use) if (is.null(use$volume)) volume_facts else use$volume
is_encrypted <- function(use, folder) {
  found <- if (!is.null(folder)) volume_of(use)(folder)
  isTRUE(found$encrypted) && !is.na(found$id)
}

seconds_since <- function(time, now) {
  now - as.numeric(as.POSIXct(time, "UTC", format = "%Y-%m-%dT%H:%M:%SZ"))
}

# ---- Authorization -------------------------------------------------------------------------

# A hash over everything that decides what a live execution does.
code_fingerprint <- function(source_root = "..") {
  root <- file.path(source_root, "backend")
  files <- c(
    list.files(file.path(root, c("R", "migrations", "definitions")), recursive = TRUE,
               full.names = TRUE),
    list.files(file.path(root, "decoder"), "[.](mjs|json)$", full.names = TRUE),
    file.path(root, c("garmin_sync.R", "superset_admin.R", "renv.lock"))
  )
  names <- substring(files, nchar(root) + 2)
  lines <- paste(names, vapply(files, file_sha256, ""))
  sha256_text(paste(sort(lines, method = "radix"), collapse = "\n"))
}

preview_stage <- function(con, use, request, ...) {
  ready <- stage_readiness(con, use, request, ...)
  code <- code_fingerprint(use$source_root)
  evidence <- recovery_evidence(con, use)
  preview <- list(
    kind = "stage", request = request, ready = ready, code = code, evidence = evidence,
    counts = list(
      requests = request$max_requests, files = request$max_files, tokens = request$max_tokens
    )
  )
  with_confirmation(con, preview, list(request, code, evidence))
}

# Only the owner calls this, through superset_admin.R. An earlier authorization ends.
authorize_stage <- function(con, use, request, confirmation, clock = sync_clock(), ...) {
  preview <- preview_stage(con, use, request, clock = clock, ...)
  require_confirmation(preview, confirmation)
  if (!all(preview$ready) || is.null(preview$evidence)) maintenance_abort("stage_not_ready")
  id <- random_id()
  ingest_transaction(con, function() {
    # The clock could have been changed since the last reading. Read now, a later change is seen.
    now <- correct_clock(con, clock, use$sync$settings$lease_seconds)
    end_authorizations(con, "replaced")
    db_execute(
      con, "INSERT INTO meta_stage_authorizations
              (authorization_id, stage, instance, code_sha256, window_start, window_end, operations,
               max_requests, max_files, max_tokens, max_executions, created_at, began_at,
               expires_at, first_revision_id, evidence)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
      id, request$stage, database_instance(con), preview$code, request$window_start,
      request$window_end, as.character(jsonlite::toJSON(request$operations)),
      request$max_requests, request$max_files, request$max_tokens, request$max_executions,
      utc_text(now), now, now + request$valid_hours * 3600, next_revision(con),
      preview$evidence
    )
    # The state before the stage has to stay available until the owner has accepted the result.
    db_execute(
      con, "UPDATE meta_backups SET held_for = ? WHERE backup_id = ?", id,
      jsonlite::fromJSON(preview$evidence)$backup_id
    )
  })
  id
}

next_revision <- function(con) {
  db_query(con, "SELECT coalesce(max(raw_revision_id), 0) + 1 AS id FROM raw_record_revisions")$id
}

end_authorizations <- function(con, reason) {
  db_execute(
    con, "UPDATE meta_stage_authorizations SET ended_at = ?, end_reason = ? WHERE ended_at IS NULL",
    utc_now(), reason
  )
}

# The owner has looked at the result of the last authorization of a stage and accepts it. Only then
# can the next stage be authorized, and the backups from before are not needed any more. What the
# provider has refused for good can be accepted, and stage-report names it. An authorization that
# was used up while something could still be read shows too little.
STAGE_ACCEPTABLE <- c("completed", "provider_refused")
accept_stage <- function(con, stage) {
  ingest_transaction(con, function() {
    last <- db_query(
      con, "SELECT authorization_id AS id, ended_at, end_reason FROM meta_stage_authorizations
            WHERE stage = ? ORDER BY created_at DESC, expires_at DESC LIMIT 1", stage
    )
    if (nrow(last) != 1 || !last$end_reason %in% STAGE_ACCEPTABLE) {
      maintenance_abort("stage_not_finished")
    }
    db_execute(
      con, "UPDATE meta_stage_authorizations SET accepted_at = ? WHERE authorization_id = ?",
      utc_now(), last$id
    )
    # Also those of earlier authorizations of this stage.
    db_execute(
      con, "UPDATE meta_backups SET held_for = NULL WHERE held_for IN (
              SELECT authorization_id FROM meta_stage_authorizations WHERE stage = ?)", stage
    )
  })
}

# ---- Use -----------------------------------------------------------------------------------

# Inside the transaction that takes the lease, so that one execution is used up with it, also if
# the process ends right after. Returns a reason to refuse, or NULL.
claim_stage <- function(sync, con, stage, now) {
  row <- as.list(db_query(
    con, "SELECT * FROM meta_stage_authorizations WHERE ended_at IS NULL AND stage = ?", stage
  ))
  if (length(row$stage) != 1) {
    return("stage_unauthorized")
  }
  if (!identical(row$instance, get_metadata(con, "instance")) ||
        !identical(row$code_sha256, sync$code)) {
    return("stage_differs")
  }
  row$operations <- as.character(unlist(jsonlite::fromJSON(row$operations)))
  # The settings can have changed since, and the row itself could have been changed.
  if (!stage_fits(sync$settings, row)) {
    return("stage_differs")
  }
  # The way back that the owner has tested has to be there still, unchanged.
  if (is.na(row$evidence) || !identical(row$evidence, sync$evidence)) {
    return("stage_recovery_differs")
  }
  if (!stage_in_time(row, now) || row$executions >= row$max_executions) {
    return("stage_ended")
  }
  if (backup_status(con, as.POSIXct(now, origin = "1970-01-01"))$backup_overdue) {
    return("backup_overdue")
  }
  db_execute(
    con, "UPDATE meta_stage_authorizations SET executions = executions + 1
          WHERE authorization_id = ?", row$authorization_id
  )
  # A deletion frees numbers, and they are used again.
  db_execute(
    con, "UPDATE meta_stage_authorizations SET first_revision_id = min(first_revision_id, ?)
          WHERE authorization_id = ?", next_revision(con), row$authorization_id
  )
  row$executions <- row$executions + 1L
  sync$stage <- row
  NULL
}

# For claim_stage(), and worked out before its transaction, because it reads the whole backup.
present_evidence <- function(con, use, stage) {
  row <- db_query(
    con, "SELECT evidence FROM meta_stage_authorizations WHERE ended_at IS NULL AND stage = ?",
    stage
  )
  if (nrow(row) == 1 && !is.na(row$evidence) && !is.null(use)) {
    recovery_evidence(con, use, jsonlite::fromJSON(row$evidence)$backup_id)
  }
}

stage_fits <- function(settings, row) {
  limit <- STAGE_LIMITS[[row$stage]]
  within <- row$max_requests <= limit$requests && row$max_files <= limit$files &&
    row$max_tokens <= limit$tokens && row$max_executions <= limit$executions &&
    row$expires_at - row$began_at <= limit$hours * 3600 + 1
  if (row$stage == "G1") {
    return(within)
  }
  within && all(row$operations %in% enabled_operations(settings)) &&
    !is.null(settings$history_start) && settings$history_start <= row$window_start &&
    length(days_between(row$window_start, row$window_end)) <= limit$days
}

# If the clock is changed, correct_clock() moves both ends with it, so the time stays as it is.
stage_in_time <- function(row, now) now < row$expires_at && now >= row$began_at
seconds_of <- function(time) {
  as.numeric(as.POSIXct(time, "UTC", format = "%Y-%m-%dT%H:%M:%SZ"))
}

stage_use <- function(con, id) {
  db_query(
    con, "SELECT count(*) AS requests, count(CASE WHEN category = 'file' THEN 1 END) AS files,
                 count(CASE WHEN category = 'token' THEN 1 END) AS tokens
          FROM sync_requests JOIN sync_runs USING (run_id) WHERE authorization_id = ?", id
  )
}

# For every request, in the transaction that counts it. It looks at the request itself and not only
# at the plan, so a mistake in the plan cannot widen the stage.
check_stage <- function(sync, category, request) {
  if (is.null(sync$stage)) {
    return(invisible())
  }
  row <- as.list(db_query(
    sync$con, "SELECT * FROM meta_stage_authorizations WHERE authorization_id = ?",
    sync$stage$authorization_id
  ))
  if (!is.na(row$ended_at) || !stage_in_time(row, sync$clock$now())) sync_stop("stage_ended")
  used <- stage_use(sync$con, row$authorization_id)
  if (used$requests >= row$max_requests || category == "file" && used$files >= row$max_files ||
        category == "token" && used$tokens >= row$max_tokens) {
    sync_stop("stage_limit")
  }
  if (category != "token" && !stage_covers(sync, row, request)) sync_stop("stage_scope")
}

stage_covers <- function(sync, row, request) {
  operations <- unlist(jsonlite::fromJSON(row$operations))
  work <- sync$work
  sent <- if (identical(request$operation, "activity_file")) {
    RECORDING_OPERATION
  } else {
    request$operation
  }
  if (is.null(work) || !identical(sent, work$operation) || !sent %in% operations) {
    return(FALSE)
  }
  inside <- function(days) all(days >= row$window_start & days <= row$window_end)
  if (sent %in% WINDOW_OPERATIONS) {
    days <- requested_days(request)
    return(length(days) == 2 && inside(days))
  }
  # One activity: the one of this item, and only if it is known to lie in the window.
  day <- db_query(
    sync$con, "SELECT a.local_date FROM core_activities a JOIN core_observations o
                 USING (observation_id)
               WHERE o.source_id = ? AND o.domain = 'activity' AND o.identity_key = ?",
    sync$source_id, work$identity_key
  )$local_date
  identical(paste0("id:", basename(request$path)), work$identity_key) && length(day) == 1 &&
    !is.na(day) && inside(day)
}

# The dates that a request really names.
requested_days <- function(request) {
  day <- "[0-9]{4}-[0-9]{2}-[0-9]{2}"
  values <- as.character(unlist(request$query))
  c(regmatches(request$path, gregexpr(day, request$path))[[1]], values[grepl(
    paste0("^", day, "$"), values
  )])
}

# What the stage leaves of each category, for the plan.
stage_capacity <- function(sync, capacity) {
  if (is.null(sync$stage)) {
    return(capacity)
  }
  used <- stage_use(sync$con, sync$stage$authorization_id)
  total <- max(0, sync$stage$max_requests - used$requests)
  list(
    json = min(capacity$json, total),
    file = min(capacity$file, total, max(0, sync$stage$max_files - used$files)),
    token = min(capacity$token, total, max(0, sync$stage$max_tokens - used$tokens))
  )
}

# The condition on sync_work for items of this stage. The values come from the checked row.
stage_condition <- function(sync) {
  if (is.null(sync$stage)) {
    return(NULL)
  }
  sprintf("AND CASE WHEN w.kind = 'window' THEN w.window_start >= '%1$s' AND w.window_end <= '%2$s'
             ELSE EXISTS (SELECT 1 FROM core_activities a JOIN core_observations o
                            USING (observation_id)
                          WHERE o.source_id = w.source_id AND o.domain = 'activity'
                            AND o.identity_key = w.identity_key
                            AND a.local_date BETWEEN '%1$s' AND '%2$s') END",
          sync$stage$window_start, sync$stage$window_end)
}

# Days of the stage that it has not read yet, newest first. Up to ninety days are read again even
# if an earlier stage had them, because repeated reading is part of what a stage shows.
stage_days <- function(sync, operation) {
  setdiff(unread_stage_days(sync, operation), open_days(sync, operation))
}

unread_stage_days <- function(sync, operation) {
  stage <- sync$stage
  since <- if (stage$stage == "G6") "" else utc_text(stage$began_at)
  done <- db_query(
    sync$con, "SELECT local_date FROM sync_coverage WHERE source_id = ? AND operation = ?
                 AND completed_at >= ? AND completed_on > local_date",
    sync$source_id, operation, since
  )$local_date
  setdiff(rev(days_between(stage$window_start, stage$window_end)), done)
}

# What a stage has not read: "none", "refused" if the provider has refused all of it for good, or
# "open" if something can still be read. A stage that has read no day at all stays open.
stage_gaps <- function(sync) {
  if (is.null(sync$stage)) {
    return("none")
  }
  windows <- intersect(WINDOW_OPERATIONS, sync$operations)
  unread <- lapply(stats::setNames(nm = windows), function(one) unread_stage_days(sync, one))
  unrefused <- lapply(windows, function(one) setdiff(unread[[one]], refused_days(sync, one)))
  blocked <- intersect(blocked_operations(sync$con), sync$operations)
  waiting <- setdiff(intersect(waiting_operations(sync), sync$operations), blocked)
  asked <- length(days_between(sync$stage$window_start, sync$stage$window_end))
  if (length(waiting) > 0 || any(lengths(unrefused) > 0)) {
    "open"
  } else if (!any(lengths(unread) > 0) && length(blocked) == 0) {
    "none"
  } else if (all(lengths(unread) == asked)) {
    "open"
  } else {
    "refused"
  }
}

waiting_operations <- function(sync) {
  db_query(sync$con, paste(
    "SELECT DISTINCT w.operation FROM sync_work w
     WHERE w.source_id = ? AND w.kind <> 'interpret' AND w.state = 'pending'", stage_condition(sync)
  ), sync$source_id)$operation
}

refused_days <- function(sync, operation) {
  refused <- db_query(
    sync$con, "SELECT window_start, window_end FROM sync_work
               WHERE source_id = ? AND operation = ? AND kind = 'window' AND state = 'failed'
                 AND reason IN ('authorization_denied', 'invalid_request', 'not_found')",
    sync$source_id, operation
  )
  unlist(lapply(seq_len(nrow(refused)), function(row) {
    days_between(refused$window_start[row], refused$window_end[row])
  }))
}

# The first stage: one exchange of the key for a token, which is then forgotten. No data is asked
# for, and the gate would refuse it. It is no synchronization: it has no plan, rules or items, and
# leaves everything that waits, failed or was interrupted as it is.
authenticate_stage <- function(path, settings, request, open_client, clock, base, source_root,
                               use) {
  if (length(setdiff(names(Filter(Negate(is.null), request)), c("mode", "stage", "retry"))) > 0 ||
        isTRUE(request$retry)) {
    return(list(state = "refused", reason = "stage_invalid"))
  }
  with_coordinator(path, settings, "incremental", function(sync) {
    sync$open_client <- open_client
    sync$operations <- sync$workloads <- character()
    check_not_cancelled(sync)
    authenticate_only(sync)
  }, clock, base, source_root, "G1", use, queue = FALSE)
}

authenticate_only <- function(sync) {
  tryCatch(
    {
      client <- sync$open_client(request_gate(sync), sync$clock)
      client$authenticate()
    },
    garmin_error = function(e) {
      if (e$category %in% GARMIN_LOCAL) sync_stop(e$category)
      token_failed(sync, e)
    }
  )
}

# ---- The end of an execution ---------------------------------------------------------------

# Before the lease is given back: look at what was stored, and end the authorization if anything is
# wrong or if nothing is left to do. Returns the outcome, which a finding turns into a failure.
settle_stage <- function(sync, outcome) {
  con <- sync$con
  # This process still holds the lock, also if the lease has just expired.
  attr(con, "write_guard") <- NULL
  id <- sync$stage$authorization_id
  sound <- check_structure(con, "quick") && check_structure(con, "full")
  if (sound && !is.null(sync$rules)) {
    new <- db_query(
      con, "SELECT raw_revision_id AS id FROM raw_record_revisions WHERE raw_revision_id >= (
              SELECT first_revision_id FROM meta_stage_authorizations WHERE authorization_id = ?)",
      id
    )$id
    if (!all(vapply(new, function(one) only_approved_fields(con, sync$rules, one), TRUE))) {
      suspend_database(database_file(con), "writes", "privacy_violated")
      sound <- FALSE
    }
  }
  used <- stage_use(con, id)
  too_many <- used$requests > sync$stage$max_requests || used$files > sync$stage$max_files ||
    used$tokens > sync$stage$max_tokens
  # There is one reason at a time, and an unapproved field weighs more.
  if (too_many && sound) suspend_database(database_file(con), "writes", "limit_exceeded")
  if (!sound || too_many) outcome <- list(state = "failed", reason = "stage_check_failed")
  reason <- if (outcome$state %in% c("failed", "cancelled")) {
    outcome$reason
  } else if (outcome$state == "finished" && is.na(outcome$reason)) {
    "completed"
  } else if (outcome$state == "finished" && sync$stage$stage != "G1" &&
               stage_gaps(sync) == "refused") {
    "provider_refused"
  } else if (sync$stage$executions >= sync$stage$max_executions ||
               used$requests >= sync$stage$max_requests) {
    "used_up"
  }
  if (!is.null(reason)) {
    ingest_transaction(con, function() {
      db_execute(
        con, "UPDATE meta_stage_authorizations SET ended_at = ?, end_reason = ?
              WHERE authorization_id = ? AND ended_at IS NULL", utc_now(), reason, id
      )
    })
  }
  outcome
}

# Does a stored text hold nothing but approved fields? Filtering it once more must change nothing.
# Recordings have their own list, which reading their manifest checks.
only_approved_fields <- function(con, rules, revision_id) {
  operation <- db_query(
    con, "SELECT operation FROM raw_records JOIN raw_record_revisions USING (raw_record_id)
          WHERE raw_revision_id = ?", revision_id
  )$operation
  if (operation == RECORDING_OPERATION) {
    return(TRUE)
  }
  tryCatch(
    {
      payload <- stored_payload(con, revision_id)
      again <- filter_record(parse_source_json(payload), rules$policy[[operation]])
      again$unlisted == 0 && identical(canonical_json(again$payload), payload)
    },
    ingest_error = function(e) FALSE
  )
}

# What a stage did, in numbers and fixed codes only. It can be shown to others.
stage_report <- function(con, stage) {
  row <- as.list(db_query(
    con, "SELECT * FROM meta_stage_authorizations WHERE stage = ?
          ORDER BY created_at DESC, expires_at DESC LIMIT 1", stage
  ))
  if (length(row$stage) != 1) maintenance_abort("stage_not_finished")
  id <- row$authorization_id
  count <- function(sql) db_query(con, sql, id)
  list(
    stage = row$stage, end_reason = row$end_reason, accepted = !is.na(row$accepted_at),
    executions = row$executions, allowed = row[c("max_requests", "max_files", "max_tokens")],
    used = as.list(stage_use(con, id)),
    runs = count("SELECT state, stop_reason AS reason, work_completed, work_failed, elapsed_s,
                    peak_memory_mib, database_growth_bytes FROM sync_runs
                  WHERE authorization_id = ? ORDER BY run_id"),
    requests = count("SELECT operation, outcome, count(*) AS n FROM sync_requests
                      JOIN sync_runs USING (run_id) WHERE authorization_id = ?
                      GROUP BY 1, 2 ORDER BY 1, 2"),
    recordings = db_query(con, "SELECT outcome, count(*) AS n FROM core_recording_states
                                GROUP BY 1 ORDER BY 1"),
    days = if (stage != "G1") stage_day_counts(con, row),
    failed_activities = if (stage != "G1") stage_failed_activities(con, row),
    suspended = !is.null(read_suspension(database_file(con)))
  )
}

# For each kind of data: how many days the authorization names, how many of them were not read, and
# how many of those the provider has refused.
stage_day_counts <- function(con, row) {
  source <- db_query(con, "SELECT source_id AS id FROM meta_sources WHERE source_key = 'garmin'")
  view <- list(con = con, source_id = source$id, stage = row)
  operations <- as.character(unlist(jsonlite::fromJSON(row$operations)))
  operations <- intersect(WINDOW_OPERATIONS, operations)
  unread <- lapply(operations, function(one) unread_stage_days(view, one))
  data.frame(
    operation = operations,
    asked = rep(length(days_between(row$window_start, row$window_end)), length(operations)),
    unread = lengths(unread),
    refused = mapply(
      function(one, days) length(intersect(days, refused_days(view, one))), operations, unread,
      USE.NAMES = FALSE
    )
  )
}

# Details and files of activities in the days of the stage that could not be read, by reason.
stage_failed_activities <- function(con, row) {
  db_query(con, paste(
    "SELECT operation, reason, count(*) AS n FROM sync_work w
     WHERE kind IN ('detail', 'recording') AND state = 'failed'",
    stage_condition(list(stage = row)),
    "GROUP BY 1, 2 ORDER BY 1, 2"
  ))
}

# ---- After a restoration -------------------------------------------------------------------

# Everything stayed stopped because nobody knew what had been asked of the provider. A day later no
# earlier request counts any more. But a pause that Garmin demanded can last longer, and only the
# owner can find out whether there was one.
release_recovery <- function(con, now = as.numeric(Sys.time())) {
  ingest_transaction(con, function() {
    halted <- db_query(con, "SELECT halted_reason FROM sync_coordinator")$halted_reason
    if (!halted %in% "recovery_unverified") maintenance_abort("recovery_not_needed")
    restored <- get_metadata(con, "restored_at")
    if (is.na(restored) || seconds_since(restored, now) < 86400) {
      maintenance_abort("recovery_too_early")
    }
    db_execute(con, "UPDATE sync_coordinator SET halted_reason = NULL")
  })
}
