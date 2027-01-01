# What to ask for, from what has been covered. Windows are whole local days, both ends included,
# as in Garmin's interface. Only the next window of each kind is put in the queue, so a long
# history does not become a long queue.

# Longest window for each operation: Garmin's limit, or 90 days for activities, which have
# pages. Longest does not mean complete: see divide_window().
sync_window_days <- function(operation) {
  if (operation == "activity_list") 90L else GARMIN_OPERATIONS[[operation]]$max_days
}
WINDOW_OPERATIONS <- c("activity_list", "daily_summary", "sleep_daily", "hrv_daily", "weight")

# How much of the past one execution takes up again, so that intervals that end together do not
# become one burst of requests.
RECONCILE_PER_RUN <- c(windows = 5L, activity_detail = 20L, original_file = 10L)

# Once for each execution.
plan_execution <- function(sync) {
  sync$today <- local_day(sync$clock)
  sync$planned_windows <- integer()
  sync$nothing_due <- character()
  # A stage reads its days, and what follows from them, but takes up nothing else again.
  if (!is.null(sync$stage)) {
    return(invisible())
  }
  if ("incremental" %in% sync$workloads) {
    # What was read longest ago first, in case the budget does not cover all.
    last_read <- db_query(
      sync$con, "SELECT operation, max(completed_at) AS at FROM sync_coverage
                 WHERE source_id = ? GROUP BY operation", sync$source_id
    )
    operations <- plannable(sync)
    last_read <- last_read$at[match(operations, last_read$operation)]
    for (operation in operations[order(last_read, na.last = FALSE)]) {
      plan_incremental(sync, operation)
    }
  }
  if ("reconciliation" %in% sync$workloads) {
    for (operation in setdiff(sync$operations, c(WINDOW_OPERATIONS, set_aside(sync)))) {
      plan_activities(sync, operation)
    }
  }
}

# Before each choice: the next window of history and of reconciliation, unless one is waiting.
plan_next <- function(sync) {
  planned_here <- c("backfill", if (is.null(sync$stage)) "reconciliation")
  for (workload in intersect(planned_here, sync$workloads)) {
    for (operation in plannable(sync)) {
      key <- paste(workload, operation)
      if (key %in% sync$nothing_due || window_waits(sync, workload, operation)) next
      planned <- sum(sync$planned_windows[operation], na.rm = TRUE)
      days <- if (workload == "backfill") {
        missing_days(sync, operation)
      } else if (planned < RECONCILE_PER_RUN["windows"]) {
        due_days(sync, operation)
      }
      if (length(days) == 0) {
        sync$nothing_due <- c(sync$nothing_due, key)
        next
      }
      add_window(sync, operation, first_run(days, sync_window_days(operation)), workload)
      if (workload == "reconciliation") {
        sync$planned_windows[operation] <- planned + 1L
      }
    }
  }
}

plannable <- function(sync) {
  setdiff(intersect(WINDOW_OPERATIONS, sync$operations), set_aside(sync))
}

# The last days again, because devices upload late and Garmin corrects. After a pause the window
# goes back to the last day that was read, which was not over then. What it cannot reach is
# found by missing_days().
plan_incremental <- function(sync, operation) {
  con <- sync$con
  start <- lookback_start(sync, operation)
  last <- db_query(
    con, "SELECT max(local_date) AS day FROM sync_coverage
          WHERE source_id = ? AND operation = ? AND completed_at IS NOT NULL",
    sync$source_id, operation
  )$day
  longest <- sync_window_days(operation)
  start <- max(min(start, last, na.rm = TRUE), add_days(sync$today, 1 - longest))
  ingest_transaction(con, function() {
    # The window of an earlier day is part of the new one.
    old <- db_query(
      con, "SELECT work_id, attempts, eligible_at, reason FROM sync_work
            WHERE source_id = ? AND operation = ? AND kind = 'window' AND workload = 'incremental'
              AND state IN ('pending', 'failed', 'review') AND window_end >= ?
              AND NOT (window_start = ? AND window_end = ?)",
      sync$source_id, operation, start, start, sync$today
    )
    for (work_id in old$work_id) {
      db_execute(
        con, "UPDATE sync_work SET state = 'cancelled', reason = 'replaced', updated_at = ?
              WHERE work_id = ?", utc_text(sync$clock$now()), work_id
      )
    }
    work_id <- add_window(sync, operation, c(start, sync$today), "incremental")
    # A new day is no reason to forget the failures and to begin with five attempts again. What
    # has failed for good gets one attempt for each new day.
    tried <- old[which.max(old$attempts), ]
    if (nrow(tried) == 1 && tried$attempts > 0) {
      db_execute(
        con, "UPDATE sync_work SET attempts = ?, eligible_at = ?, reason = ?
              WHERE work_id = ? AND state = 'pending' AND attempts = 0",
        min(tried$attempts, sync$settings$recovery_attempts - 1), tried$eligible_at, tried$reason,
        work_id
      )
    }
  })
}

lookback_start <- function(sync, operation) {
  add_days(sync$today, 1 - sync$settings[[paste0("lookback_", operation)]])
}

# `range` is the first and the last day.
add_window <- function(sync, operation, range, workload, reopen = FALSE) {
  add <- function() {
    add_work(sync, list(
      kind = "window", operation = operation, window_start = range[1], window_end = range[2],
      workload = workload, period_end = range[2]
    ), reopen = reopen)
  }
  if (RSQLite::sqliteIsTransacting(sync$con)) add() else ingest_transaction(sync$con, add)
}

window_waits <- function(sync, workload, operation) {
  nrow(db_query(
    sync$con, paste("SELECT 1 FROM sync_work w
                     WHERE source_id = ? AND workload = ? AND operation = ? AND kind = 'window'
                       AND state IN ('pending', 'running')", stage_condition(sync), "LIMIT 1"),
    sync$source_id, workload, operation
  )) > 0
}

# ---- Days --------------------------------------------------------------------------------

# The newest days of a series, up to a gap or the limit. `days` are sorted, first the one to
# start with, then downward.
first_run <- function(days, longest) {
  number <- as.integer(as.Date(days))
  run <- number[1] - seq_len(min(longest, length(number))) + 1L
  gap <- which(!run %in% number)
  if (length(gap) > 0) run <- run[seq_len(gap[1] - 1L)]
  format(as.Date(range(run), origin = "1970-01-01"))
}

# Days before the lookback that have never been read completely, newest first. The owner's
# earliest day is the end. Empty windows are not. Without that setting, only gaps after the
# first day that was read are filled. A day that was read before it was over counts as missing.
missing_days <- function(sync, operation) {
  if (!is.null(sync$stage)) {
    return(stage_days(sync, operation))
  }
  covered <- db_query(
    sync$con, "SELECT local_date, coalesce(completed_on > local_date, 0) AS settled
               FROM sync_coverage WHERE source_id = ? AND operation = ?", sync$source_id, operation
  )
  first <- sync$settings$history_start
  if (is.null(first)) first <- suppressWarnings(min(covered$local_date, na.rm = TRUE))
  last <- add_days(lookback_start(sync, operation), -1)
  if (is.na(first) || nrow(covered) == 0 && is.null(sync$settings$history_start) || first > last) {
    return(character())
  }
  days <- format(seq(as.Date(last), as.Date(first), by = -1))
  setdiff(days, c(covered$local_date[covered$settled == 1], open_days(sync, operation)))
}

# Days whose last complete read is older than the interval, longest ago first.
overdue_days <- function(sync, operation) {
  db_query(
    sync$con, "SELECT local_date FROM sync_coverage
               WHERE source_id = ? AND operation = ? AND completed_at < ? AND local_date < ?
               ORDER BY date(completed_at), local_date DESC",
    sync$source_id, operation, reconcile_before(sync, operation), lookback_start(sync, operation)
  )$local_date
}

# Those of them that no item stands for yet.
due_days <- function(sync, operation) {
  setdiff(overdue_days(sync, operation), open_days(sync, operation))
}

reconcile_before <- function(sync, operation) {
  utc_text(sync$clock$now() - sync$settings[[paste0("reconcile_", operation)]] * 86400)
}

# Days that some item already stands for, also one that needs the owner.
open_days <- function(sync, operation) {
  open <- db_query(
    sync$con, "SELECT window_start, window_end FROM sync_work
               WHERE source_id = ? AND operation = ? AND kind = 'window'
                 AND state IN ('pending', 'running', 'failed', 'review')",
    sync$source_id, operation
  )
  unlist(lapply(seq_len(nrow(open)), function(row) {
    days_between(open$window_start[row], open$window_end[row])
  }))
}

days_between <- function(first, last) format(seq(as.Date(first), as.Date(last), by = 1))

# ---- Single activities -------------------------------------------------------------------

# Activities whose detail or file was never read, or longer ago than the interval. One that has
# failed is taken up again after the same interval, for example because Garmin had no file then.
# But not if Garmin refused the request itself.
DUE_ACTIVITIES <- "
  FROM (
    SELECT o.identity_key, coalesce(a.local_date, substr(v.created_at, 1, 10)) AS day,
           (SELECT max(t.retrieved_at_utc) FROM raw_records r
              JOIN raw_record_revisions n USING (raw_record_id)
              JOIN raw_retrievals t USING (raw_revision_id)
            WHERE r.source_id = o.source_id AND r.operation = ?1
              AND r.identity_key = o.identity_key) AS last_read
    FROM core_observations o
    JOIN core_activities a USING (observation_id)
    JOIN core_observation_versions v ON v.observation_version_id = o.current_version_id
    WHERE o.source_id = ?2 AND (?1 <> 'original_file' OR a.is_manual IS NOT 1)
  ) d
  WHERE (last_read IS NULL OR last_read < ?3)
    AND NOT EXISTS (
      SELECT 1 FROM sync_work w
      WHERE w.source_id = ?2 AND w.operation = ?1 AND w.identity_key = d.identity_key
        AND w.kind <> 'interpret'
        AND (w.state IN ('pending', 'running', 'review')
             OR w.state = 'failed' AND (w.updated_at >= ?3
               OR w.reason IN ('authorization_denied', 'invalid_request'))))
    AND NOT EXISTS (
      SELECT 1 FROM meta_deletion_suppressions s
      WHERE s.source_id = ?2 AND s.domain = 'activity' AND s.identity_key = d.identity_key)"

plan_activities <- function(sync, operation) {
  due <- db_query(
    sync$con, paste(
      "SELECT identity_key, day", DUE_ACTIVITIES, "ORDER BY last_read, day DESC LIMIT ?4"
    ), operation, sync$source_id, reconcile_before(sync, operation), RECONCILE_PER_RUN[[operation]]
  )
  ingest_transaction(sync$con, function() {
    for (row in seq_len(nrow(due))) {
      add_activity(
        sync, operation, due$identity_key[row], "reconciliation", due$day[row], reopen = TRUE
      )
    }
  })
}

add_activity <- function(sync, operation, identity_key, workload, period_end,
                         depends_on = NA_integer_, reopen = FALSE) {
  item <- list(
    kind = if (operation == RECORDING_OPERATION) "recording" else "detail", operation = operation,
    identity_key = identity_key, workload = workload, period_end = period_end,
    depends_on = depends_on
  )
  parent <- db_query(sync$con, "SELECT state FROM sync_work WHERE work_id = ?", depends_on)$state
  if (any(parent %in% c("failed", "review"))) {
    # It would wait forever. It is taken up when the parent succeeds after all.
    item[c("state", "reason")] <- list("failed", "dependency_failed")
    reopen <- FALSE
  }
  add_work(sync, item, reopen = reopen)
}
