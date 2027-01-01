# Who may synchronize. Two things are needed, and each covers a weakness of the other:
#
# - The process lock proves that no other coordinator is alive, so none can still be waiting for
#   an answer from the provider. A clock cannot prove that.
# - The lease in the database has a number, the fence, that grows with every owner. Every write
#   checks it under the write lock, so an owner that was replaced cannot save anything.
#
# A new owner needs the lock AND a lease that is free or has expired. If either is missing,
# nothing starts.

# Stops an execution in an orderly way. It passes through every other error handler.
sync_stop <- function(reason, category = NULL) {
  stop(structure(
    class = c("sync_stop", "error", "condition"),
    list(message = paste("Synchronization stops:", reason), call = NULL, reason = reason,
         category = category)
  ))
}

# How an execution ends for each reason. Everything that is not here failed.
SYNC_SUSPENDED <- c("budget", "cooldown", "deadline", "provider_unavailable")

# Take ownership, clean up after an earlier owner, and run `fn(sync)`. `sync` is an environment
# with everything an execution needs. Without `queue`, nothing that waits or was left behind is
# touched. Returns list(state, reason, run_id).
with_coordinator <- function(path, settings, mode, fn, clock = sync_clock(),
                             base = dirname(tempdir()), source_root = "..", stage = NULL,
                             use = NULL, queue = TRUE) {
  release <- take_process_lock(paste0(path, ".sync-lock"))
  if (is.null(release)) {
    return(list(state = "refused", reason = "already_running"))
  }
  on.exit(release())
  if (!is.null(read_suspension(path))) {
    return(list(state = "refused", reason = "suspended"))
  }
  with_database(path, function(con) {
    # What is being deleted must not come back, and nothing may be added in the middle of it.
    if (nrow(open_deletions(con)) > 0) {
      return(list(state = "refused", reason = "privacy_pending"))
    }
    refused <- directives_refusal(con, use, mode)
    if (!is.null(refused)) {
      return(list(state = "refused", reason = refused))
    }
    # Without this, macOS may lose the last commits in a power failure, and with them requests
    # that were already sent. No effect on Linux.
    DBI::dbExecute(con, "PRAGMA fullfsync = ON")
    sync <- new.env(parent = emptyenv())
    sync$path <- path
    sync$settings <- settings
    sync$clock <- clock
    sync$mode <- mode
    sync$base <- base
    sync$source_root <- source_root
    sync$started <- sync$beat <- clock$uptime()
    sync$completed <- sync$failed <- sync$failures <- 0L
    sync$refusals <- integer()
    sync$days_read <- list()
    sync$up_to_date <- FALSE
    limit <- if (mode == "backfill") settings$backfill_seconds else settings$incremental_seconds
    sync$seconds <- limit - settings$shutdown_seconds
    sync$queue <- queue
    if (!is.null(stage)) {
      sync$code <- code_fingerprint(source_root)
      sync$evidence <- present_evidence(con, use, stage)
    }
    refused <- take_lease(sync, con, stage)
    if (!is.null(refused)) {
      return(list(state = "refused", reason = refused))
    }
    sync$con <- fenced(con, sync)
    outcome <- tryCatch(
      {
        if (queue) recover(sync)
        fn(sync)
        list(state = "finished", reason = c(sync$note, NA_character_)[1])
      },
      sync_stop = function(e) stopped(e$reason),
      ingest_error = function(e) stopped(e$code),
      superset_config_error = function(e) stopped("workspace_unsafe"),
      interrupt = function(e) stopped("owner_request"),
      # The library's text could quote data, so it is not kept.
      error = function(e) stopped("internal_error")
    )
    if (!is.null(sync$stage)) outcome <- settle_stage(sync, outcome)
    finish_run(sync, outcome)
    c(outcome, run_id = sync$run_id)
  })
}

# A deleted observation must not come back because its row in the list is gone. So whatever reads
# from the provider needs the list, the file beside the database and the backup disk to agree.
# Without the provider nothing can come back, and the disk may be away. Returns a reason, or NULL.
directives_refusal <- function(con, use, mode) {
  problem <- anchor_problem(con)
  if (!is.null(problem) || mode == "local") {
    return(problem)
  }
  # There never was a ledger, and no place for one is known.
  if (is.null(use$backup$dir) && is.null(use$backup$problem) &&
        is.na(get_metadata(con, "backup_destination")) && directives_state(con)$generation == 0) {
    return(NULL)
  }
  if (is.null(use)) {
    return("backup_disk_missing")
  }
  tryCatch(
    ledger_problem(con, open_destination(con, use$config, use$backup, use$source_root)),
    maintenance_error = function(e) "backup_disk_missing",
    superset_config_error = function(e) "backup_disk_missing"
  )
}

stopped <- function(reason) {
  state <- if (reason %in% SYNC_SUSPENDED) {
    "suspended"
  } else if (reason == "owner_request") {
    "cancelled"
  } else {
    "failed"
  }
  list(state = state, reason = reason)
}

# NULL if this process is the owner now, or else the reason. The run is recorded in the same step,
# and with it that one execution of the stage is used.
take_lease <- function(sync, con, stage = NULL) {
  settings <- sync$settings
  ingest_transaction(con, function() {
    now <- correct_clock(con, sync$clock, settings$lease_seconds)
    lease <- db_query(con, "SELECT held, expires_at, fence FROM sync_coordinator")
    if (lease$held == 1 && lease$expires_at > now) {
      return("lease_held")
    }
    refused <- if (!is.null(stage)) claim_stage(sync, con, stage, now)
    if (!is.null(refused)) {
      return(refused)
    }
    sync$fence <- lease$fence + 1L
    db_execute(
      con, "UPDATE sync_coordinator SET fence = ?, held = 1, expires_at = ?", sync$fence,
      now + settings$lease_seconds
    )
    sync$source_id <- ensure_source(con, "garmin")
    db_execute(
      con, "UPDATE sync_runs SET state = 'interrupted', stop_reason = 'restart', finished_at = ?
            WHERE state = 'running'", utc_text(now)
    )
    sync$run_id <- db_query(
      con, "INSERT INTO sync_runs (fence, mode, state, started_at, authorization_id,
                                   open_work_before)
            VALUES (?, ?, 'running', ?, ?,
                    (SELECT count(*) FROM sync_work WHERE state = 'pending'))
            RETURNING run_id", sync$fence, sync$mode, utc_text(now),
      c(sync$stage$authorization_id, NA_character_)[1]
    )$run_id
    sync$bytes_before <- database_bytes(con)
    NULL
  })
}

# The connection for all writes of this owner. Every write transaction checks the lease first and
# renews it when the heartbeat is due, so whatever makes progress keeps it. R cannot renew it
# while it waits, and does not need to: each single wait is shorter than the lease.
fenced <- function(con, sync) {
  attr(con, "write_guard") <- function() {
    valid <- function(now) {
      nrow(db_query(
        con, "SELECT 1 FROM sync_coordinator WHERE fence = ? AND held = 1 AND expires_at > ?",
        sync$fence, now
      )) == 1
    }
    now <- sync$clock$now()
    due <- sync$clock$uptime() - sync$beat >= sync$settings$heartbeat_seconds
    # If only the clock was changed, the lease is still good. And a new time must not be stored
    # before the old ones are corrected, or it would be corrected as well.
    if (due || !valid(now)) now <- correct_clock(con, sync$clock, sync$settings$lease_seconds)
    if (!valid(now)) sync_stop("lease_lost")
    if (due) {
      db_execute(
        con, "UPDATE sync_coordinator SET expires_at = ?", now + sync$settings$lease_seconds
      )
      sync$beat <- sync$clock$uptime()
    }
  }
  con
}

# Seconds left before the orderly end of this execution has to begin.
time_left <- function(sync) sync$seconds - (sync$clock$uptime() - sync$started)

# Wait without losing the lease and never beyond the deadline.
pause <- function(sync, seconds) {
  if (seconds >= time_left(sync)) sync_stop("deadline")
  until <- sync$clock$uptime() + seconds
  repeat {
    left <- until - sync$clock$uptime()
    if (left <= 0) break
    sync$clock$sleep(min(left, sync$settings$heartbeat_seconds))
    ingest_transaction(sync$con, function() check_not_cancelled(sync))
  }
}

check_not_cancelled <- function(sync) {
  asked <- db_query(
    sync$con, "SELECT cancel_requested AS asked FROM sync_runs WHERE run_id = ?", sync$run_id
  )$asked
  if (asked == 1) sync_stop("owner_request")
}

# ---- After an interruption -----------------------------------------------------------

# Bring everything that an earlier owner left behind into a definite state. Nothing that was
# saved is touched, and requests that were counted stay counted.
recover <- function(sync) {
  con <- sync$con
  began <- sync$clock$uptime()
  interrupt_batches(con)
  ingest_transaction(con, function() {
    stopped <- db_query(con, "SELECT * FROM sync_work WHERE state = 'running'")
    for (row in seq_len(nrow(stopped))) {
      # It counts as an attempt, so that work that ends the process cannot do so forever.
      postpone_work(sync, as.list(stopped[row, ]), "restart", wait = FALSE)
    }
    # One that nobody used to its end. Its requests are then ordinary history.
    db_execute(
      con, "UPDATE meta_stage_authorizations SET ended_at = ?, end_reason = 'expired'
            WHERE ended_at IS NULL AND expires_at <= ?", utc_now(), sync$clock$now()
    )
  })
  clean_workspaces(sync$base, sync$source_root)
  remove_old_logs(sync)
  ingest_transaction(con, function() {
    db_execute(
      con, "UPDATE sync_runs SET recovery_s = ? WHERE run_id = ?",
      sync$clock$uptime() - began, sync$run_id
    )
  })
}

# The last execution that read the latest days of everything, and in which nothing failed or was
# missing. By number and not by time, because the clock could have been ahead.
LAST_SUCCESS <- "
  FROM sync_runs
  WHERE state = 'finished' AND stop_reason IS NULL AND work_failed = 0 AND up_to_date = 1
  ORDER BY run_id DESC LIMIT 1"

# Operational history goes after 30 days, except for the last success. Waiting work, work that
# needs the owner, coverage, absence checks and recording checks are not history and stay.
remove_old_logs <- function(sync) {
  con <- sync$con
  before <- utc_text(sync$clock$now() - SYNC_LOG_DAYS * 86400)
  ingest_transaction(con, function() {
    db_execute(con, "
      DELETE FROM sync_requests WHERE dispatched_at < ? AND counted_at < ?
        -- They count for as long as the owner's authorization is open, whatever the clock says.
        AND run_id NOT IN (SELECT run_id FROM sync_runs JOIN meta_stage_authorizations
                             USING (authorization_id) WHERE ended_at IS NULL)",
               before, sync$clock$now() - 86400)
    db_execute(
      con, "DELETE FROM sync_work WHERE state IN ('completed', 'cancelled') AND updated_at < ?",
      before
    )
    db_execute(
      con, paste(
        "DELETE FROM sync_runs WHERE started_at < ? AND run_id <> ?
           AND run_id NOT IN (SELECT run_id FROM sync_requests)
           AND run_id NOT IN (SELECT run_id", LAST_SUCCESS, ")"
      ), before, sync$run_id
    )
  })
}

# ---- The end of an execution ---------------------------------------------------------

# Without the lease, or if the database refuses it, nothing is written: the next owner marks this
# run as interrupted.
finish_run <- function(sync, outcome) {
  con <- sync$con
  note_memory(sync)
  tryCatch(
    ingest_transaction(con, function() {
      # Only an unexpected end leaves something running.
      open <- db_query(con, "SELECT * FROM sync_work WHERE state = 'running'")
      for (row in if (sync$queue) seq_len(nrow(open))) {
        if (outcome$state == "cancelled") {
          release_work(sync, open$work_id[row])
        } else {
          postpone_work(sync, as.list(open[row, ]), outcome$reason)
        }
      }
      db_execute(
        con, "UPDATE sync_runs SET state = ?, stop_reason = ?, finished_at = ?, elapsed_s = ?,
                peak_memory_mib = ?, database_growth_bytes = ?, work_completed = ?, work_failed = ?,
                up_to_date = ?,
                open_work_after = (SELECT count(*) FROM sync_work WHERE state = 'pending')
              WHERE run_id = ?",
        outcome$state, outcome$reason, utc_text(sync$clock$now()),
        sync$clock$uptime() - sync$started, sync$peak_memory,
        database_bytes(con) - sync$bytes_before, sync$completed, sync$failed,
        as.integer(sync$up_to_date), sync$run_id
      )
      db_execute(con, "UPDATE sync_coordinator SET held = 0 WHERE fence = ?", sync$fence)
    }),
    sync_stop = function(e) NULL, ingest_error = function(e) NULL
  )
  log_event(
    if (outcome$state == "failed") "warn" else "info", "synchronization_ended",
    run = sync$run_id, state = outcome$state, reason = outcome$reason
  )
}

database_bytes <- function(con) {
  pages <- db_query(
    con, "SELECT page_count * page_size AS n FROM pragma_page_count, pragma_page_size"
  )
  pages$n
}

note_memory <- function(sync) {
  mib <- ps::ps_memory_info(ps::ps_handle())[["rss"]] / 1024^2
  sync$peak_memory <- max(sync$peak_memory, mib)
}
