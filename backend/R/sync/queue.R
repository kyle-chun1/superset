# The queue: what is to be done, in the table sync_work. Few states are stored. The others follow
# from them and from the time:
#
#   pending    can be done now, or waits for its parent, for `eligible_at`, for a budget or for
#              the end of a cooldown
#   running    being done by the present owner
#   completed  the answer was read and saved. For a local item: interpreted
#   failed     not repeated by itself. Only the owner, or a change at the provider, reopens it
#   review     nothing failed, but only the owner or new data can decide
#   cancelled  replaced by smaller items, or not wanted any more
#
# Everything here is called inside a transaction, together with the data it belongs to.

WORK_FIELDS <- c(
  "kind", "operation", "identity_key", "batch_id", "window_start", "window_end", "workload",
  "period_end", "depends_on", "state", "reason", "eligible_at"
)

# Add an item, or find the open one for the same thing. `reopen` also takes up one that has
# failed, because something has changed. Returns the identifier.
add_work <- function(sync, item, reopen = FALSE) {
  con <- sync$con
  item <- utils::modifyList(list(state = "pending", eligible_at = 0), item)
  values <- lapply(stats::setNames(nm = WORK_FIELDS), function(name) c(item[[name]], NA)[1])
  now <- utc_text(sync$clock$now())
  added <- do.call(db_query, c(
    list(con, sprintf(
      "INSERT INTO sync_work (source_id, created_at, updated_at, %s) VALUES (?, ?, ?%s)
       ON CONFLICT DO NOTHING RETURNING work_id",
      paste(WORK_FIELDS, collapse = ", "), strrep(", ?", length(WORK_FIELDS))
    ), sync$source_id, now, now), unname(values)
  ))
  if (nrow(added) == 1) {
    return(added$work_id)
  }
  open <- db_query(
    con, "SELECT work_id, state, workload FROM sync_work
          WHERE source_id = ? AND kind = ? AND operation = ? AND identity_key IS ?
            AND window_start IS ? AND window_end IS ? AND batch_id IS ?
            AND state IN ('pending', 'running', 'failed', 'review')",
    sync$source_id, values$kind, values$operation, values$identity_key, values$window_start,
    values$window_end, values$batch_id
  )
  if (reopen && open$state %in% c("failed", "review")) {
    reopen_work(sync, open$work_id, values$depends_on)
  }
  if (values$workload == "incremental" && open$workload != "incremental") {
    db_execute(
      con, "UPDATE sync_work SET workload = 'incremental', period_end = ? WHERE work_id = ?",
      values$period_end, open$work_id
    )
  }
  open$work_id
}

# Without a new parent it keeps the old one, unless that will not be completed any more.
reopen_work <- function(sync, work_id, depends_on = NA_integer_) {
  db_execute(
    sync$con, "UPDATE sync_work SET state = 'pending', reason = NULL, attempts = 0,
                 eligible_at = 0, next_offset = 0, updated_at = ?,
                 depends_on = CASE WHEN ? < work_id THEN ? ELSE (
                   SELECT p.work_id FROM sync_work p WHERE p.work_id = sync_work.depends_on
                     AND p.state IN ('pending', 'running', 'completed')) END
               WHERE work_id = ?",
    utc_text(sync$clock$now()), depends_on, depends_on, work_id
  )
}

start_work <- function(sync, work) {
  changed <- db_execute(
    sync$con, "UPDATE sync_work SET state = 'running', reason = NULL, updated_at = ?
               WHERE work_id = ? AND state = 'pending'",
    utc_text(sync$clock$now()), work$work_id
  )
  if (changed != 1) ingest_abort("invalid_argument")
}

# The end of an item. What depends on it cannot wait forever, so it fails too, unless the parent
# was completed.
finish_work <- function(sync, work_id, state, reason = NA_character_) {
  changed <- db_execute(
    sync$con, "UPDATE sync_work SET state = ?, reason = ?, updated_at = ?
               WHERE work_id = ? AND state IN ('pending', 'running')",
    state, reason, utc_text(sync$clock$now()), work_id
  )
  if (changed != 1) ingest_abort("invalid_argument")
  if (state != "completed") {
    children <- db_query(
      sync$con, "SELECT work_id FROM sync_work WHERE depends_on = ? AND state = 'pending'", work_id
    )$work_id
    for (child in children) {
      finish_work(
        sync, child, if (state == "cancelled") "cancelled" else "failed", "dependency_failed"
      )
    }
  }
}

# Not done, for a reason outside the item, such as a used up budget. It keeps its place.
release_work <- function(sync, work_id) {
  db_execute(
    sync$con, "UPDATE sync_work SET state = 'pending', updated_at = ?
               WHERE work_id = ? AND state = 'running'", utc_text(sync$clock$now()), work_id
  )
}

# Not done, for a reason that may pass. After the last attempt it has failed. Attempts count over
# all executions, also if a part was saved: else a list whose second page fails would never end.
postpone_work <- function(sync, work, reason, wait = TRUE) {
  attempts <- work$attempts + 1L
  db_execute(
    sync$con, "UPDATE sync_work SET attempts = ? WHERE work_id = ?", attempts, work$work_id
  )
  if (attempts >= sync$settings$recovery_attempts) {
    finish_work(sync, work$work_id, "failed", reason)
    return("failed")
  }
  delay <- if (wait) min(sync$settings$recovery_wait * 4^(attempts - 1), 86400) else 0
  db_execute(
    sync$con, "UPDATE sync_work SET state = 'pending', reason = ?, eligible_at = ?,
                 updated_at = ? WHERE work_id = ?",
    reason, sync$clock$now() + delay, utc_text(sync$clock$now()), work$work_id
  )
  "pending"
}

# The owner asks to try again what has failed. This removes no cooldown, no budget and no
# suppression. Returns the number of items.
retry_failed <- function(sync) {
  con <- sync$con
  ingest_transaction(con, function() {
    # A stop after a restoration is another matter: see release_recovery().
    db_execute(con, "UPDATE sync_coordinator SET halted_reason = NULL
                     WHERE halted_reason = 'authentication_failed'")
    # Parents first, so that children find them open.
    failed <- db_query(
      con, "SELECT work_id, operation, identity_key FROM sync_work
            WHERE state IN ('failed', 'review') ORDER BY work_id"
    )
    wanted <- vapply(seq_len(nrow(failed)), function(row) {
      !is_suppressed_work(sync, failed[row, ])
    }, TRUE)
    for (work_id in failed$work_id[wanted]) reopen_work(sync, work_id)
    # And what waits for its next attempt does not wait any longer.
    db_execute(
      con, "UPDATE sync_work SET eligible_at = 0 WHERE state = 'pending' AND reason IS NOT NULL"
    )
    for (work_id in failed$work_id[!wanted]) {
      db_execute(
        con, "UPDATE sync_work SET state = 'cancelled', reason = 'suppressed' WHERE work_id = ?",
        work_id
      )
    }
    sum(wanted)
  })
}

is_suppressed_work <- function(sync, work) {
  !is.na(work$identity_key) &&
    is_suppressed(sync$con, sync$source_id, operation_domain(work$operation), work$identity_key)
}

# The original file is a third form of an activity.
operation_domain <- function(operation) {
  if (operation == RECORDING_OPERATION) "activity" else RAW_OPERATIONS[[operation]]$domain
}

# ---- What comes next -----------------------------------------------------------------

READY <- "
  FROM sync_work w LEFT JOIN sync_work p ON p.work_id = w.depends_on
  WHERE w.state = 'pending' AND w.eligible_at <= ? AND (p.work_id IS NULL OR p.state = 'completed')"

# Local work is always done first. It costs no request, and later items need its result.
next_local <- function(sync) {
  row <- db_query(
    sync$con, paste("SELECT w.*", READY, "AND w.kind = 'interpret' ORDER BY w.work_id LIMIT 1"),
    sync$clock$now()
  )
  if (nrow(row) == 1) as.list(row)
}

# The next item that needs the provider, or NULL if there is none. Among the kinds of workload
# with something to do, the one that is furthest behind its share comes first, so an unused share
# goes to the others. The shares are measured in requests of the last 24 hours, which makes them
# hold across executions with small budgets.
next_provider <- function(sync) {
  operations <- setdiff(sync$operations, set_aside(sync))
  if (!decoder_ready(sync)) operations <- setdiff(operations, RECORDING_OPERATION)
  left <- request_capacity(sync)
  # At the end of an execution a file does not fit any more, but other work may.
  time_for_file <- time_left(sync) >= seconds_needed(sync, "file")
  possible <- if (left$file > 0 && time_for_file) {
    operations
  } else {
    setdiff(operations, RECORDING_OPERATION)
  }
  ready <- if (left$json > 0) ready_work(sync, possible) else list()
  if (length(ready) == 0) {
    # Something is waiting, and only a limit is in the way.
    if (length(ready_work(sync, operations)) > 0) {
      sync_stop(if (left$json > 0 && left$file > 0) "deadline" else "budget")
    }
    return(NULL)
  }
  as.list(ready[[furthest_behind(sync, names(ready))]])
}

# The first item of each workload. What an earlier execution has left over comes first, because
# with a small budget the recent days, which every execution reads again, would otherwise use all
# of it. Then the newest period, and in it lists before single activities before files.
ready_work <- function(sync, operations) {
  # Names and numbers from this code and the database's own keys, never outside data.
  among <- function(values) paste0("'", values, "'", collapse = ", ")
  sql <- paste(
    "SELECT w.*", READY, "AND w.kind <> 'interpret' AND w.workload = ?
       AND w.operation IN (", among(c(operations, "none")), ")",
    if (!is.null(sync$targets)) paste("AND w.work_id IN (", among(sync$targets), ")"),
    stage_condition(sync),
    "ORDER BY w.work_id > ?, w.period_end DESC,
       CASE w.kind WHEN 'window' THEN 0 WHEN 'detail' THEN 1 ELSE 2 END, w.work_id LIMIT 1"
  )
  ready <- lapply(stats::setNames(nm = sync$workloads), function(workload) {
    db_query(sync$con, sql, sync$clock$now(), workload, sync$left_over)
  })
  Filter(function(row) nrow(row) == 1, ready)
}

furthest_behind <- function(sync, workloads) {
  now <- sync$clock$now()
  backfill <- db_query(
    sync$con, "SELECT 1 FROM sync_work WHERE state IN ('pending', 'running')
                 AND workload = 'backfill' LIMIT 1"
  )
  shares <- SYNC_SHARES[[if (nrow(backfill) > 0) "during" else "after"]][workloads]
  used <- db_query(
    sync$con, "SELECT workload, count(*) AS n FROM sync_requests
               WHERE category <> 'token' AND counted_at > ? GROUP BY workload", now - 86400
  )
  used <- stats::setNames(used$n, used$workload)[workloads]
  used[is.na(used)] <- 0
  # Ties go to the larger share.
  order(used / shares, -shares)[1]
}

# Kinds of data that the provider does not allow at all. Only the owner takes them up again.
#
# Many refusals are not enough, because old data that is refused, however much it is, says nothing
# about the rest. The newest data has to be refused as well:
# - Data by day: access to the latest days is refused. Or the requests for them and for many
#   other ranges are invalid, and no day was ever read.
# - Details and files: many are refused without any answer since, and so are those of the newest
#   activities that there was an answer for.
REFUSALS_IN_ALL <- 9L
REFUSALS_IN_A_ROW <- 3L
REFUSED <- "state = 'failed' AND reason IN ('authorization_denied', 'invalid_request')"
blocked_operations <- function(con) {
  by_day <- db_query(
    con, paste("SELECT operation FROM sync_work w WHERE kind = 'window' AND", REFUSED, "
      GROUP BY operation
      HAVING max(workload = 'incremental' AND reason = 'authorization_denied')
        OR max(workload = 'incremental') AND count(*) >= ? AND NOT EXISTS (
          SELECT 1 FROM sync_coverage c
          WHERE c.operation = w.operation AND c.completed_at IS NOT NULL)"), REFUSALS_IN_ALL
  )$operation
  single <- db_query(
    con, paste("SELECT operation FROM sync_work w WHERE kind IN ('detail', 'recording') AND",
               REFUSED, "
        AND NOT EXISTS (
          SELECT 1 FROM meta_ingestion_batches b
          WHERE b.operation = w.operation AND b.state = 'complete' AND b.batch_id > (
            SELECT max(c.batch_id) FROM meta_ingestion_batches c WHERE c.sync_work_id = w.work_id))
      GROUP BY operation HAVING count(*) >= ?"), REFUSALS_IN_ALL
  )$operation
  c(by_day, Filter(function(operation) newest_refused(con, operation), single))
}

newest_refused <- function(con, operation) {
  db_query(
    con, paste("SELECT count(*) AS n FROM (
        SELECT EXISTS (
          SELECT 1 FROM sync_work w WHERE w.source_id = o.source_id AND w.operation = ?1
            AND w.identity_key = o.identity_key AND", REFUSED, ") AS refused
        FROM core_activities a JOIN core_observations o USING (observation_id)
        WHERE refused OR EXISTS (
          SELECT 1 FROM raw_records r WHERE r.source_id = o.source_id AND r.operation = ?1
            AND r.identity_key = o.identity_key)
        ORDER BY a.local_date DESC, a.observation_id DESC LIMIT ?2)
      WHERE refused"), operation, REFUSALS_IN_A_ROW
  )$n == REFUSALS_IN_A_ROW
}

# And what was refused several times in a row is left alone until the next execution. By then
# each refused item has failed, so the next execution gets further.
set_aside <- function(sync) {
  c(blocked_operations(sync$con), names(which(sync$refusals >= REFUSALS_IN_A_ROW)))
}
note_refusal <- function(sync, operation, state, reason) {
  if (state == "completed") {
    sync$refusals[operation] <- 0L
  } else if (state == "failed" && reason %in% c("authorization_denied", "invalid_request")) {
    sync$refusals[operation] <- sum(sync$refusals[operation], na.rm = TRUE) + 1L
  }
}
