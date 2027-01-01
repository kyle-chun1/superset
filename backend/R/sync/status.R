# What the database says about synchronization, for the API and the command. Read-only. It
# contains counts, times and fixed codes, and no measurement, identifier, path or setting that
# is a secret. "Finished" means that an execution did what it could then, and not that all
# history is there: that is what coverage and backfill say.

sync_status <- function(con, sync_config, clock = sync_clock()) {
  settings <- sync_config$settings
  now <- clock$now()
  one <- function(sql, ...) as.list(db_query(con, sql, ...))
  source_id <- c(
    one("SELECT source_id FROM meta_sources WHERE source_key = 'garmin'")$source_id, 0L
  )
  # What the planner looks at, without the right to change anything.
  view <- list(
    con = con, source_id = source_id[1], settings = settings, clock = clock, today = local_day(
      clock
    )
  )
  owner <- one("SELECT held AND expires_at > ? AS active, cooldown_until, cooldown_reason,
                       halted_reason FROM sync_coordinator", now)
  run <- last_run(con, owner$active == 1)
  cooling <- !is.na(owner$cooldown_until) && owner$cooldown_until > now
  list(
    state = if (is.null(run)) "never_run" else run$state,
    reason = if (is.null(run)) NA_character_ else run$reason,
    settings_valid = is.null(sync_config$problem),
    last_run = run[setdiff(names(run), c("state", "reason"))],
    last_success_at = c(one(paste("SELECT finished_at", LAST_SUCCESS))$finished_at, NA)[1],
    domains = domain_coverage(view),
    backfill = backfill_progress(view),
    activities = activity_counts(view),
    recordings = recording_counts(con),
    work = one("SELECT
        count(CASE WHEN w.state = 'pending' AND w.eligible_at <= ?1
                     AND coalesce(p.state, 'completed') = 'completed' THEN 1 END) AS ready,
        count(CASE WHEN w.state = 'pending' AND NOT (w.eligible_at <= ?1
                     AND coalesce(p.state, 'completed') = 'completed') THEN 1 END) AS waiting,
        count(CASE WHEN w.state = 'running' THEN 1 END) AS running,
        count(CASE WHEN w.state = 'failed' THEN 1 END) AS failed,
        count(CASE WHEN w.state = 'review' THEN 1 END) AS review
      FROM sync_work w LEFT JOIN sync_work p ON p.work_id = w.depends_on", now),
    outdated_interpretations = outdated_interpretations(con),
    absent_records = nrow(absent_records(con, settings$absence_checks)),
    budgets = budgets_left(con, settings, now),
    cooldown_until = if (cooling) utc_text(owner$cooldown_until) else NA_character_,
    cooldown_reason = if (cooling) owner$cooldown_reason else NA_character_,
    credential_refused = owner$halted_reason %in% "authentication_failed",
    recovery_unverified = owner$halted_reason %in% "recovery_unverified",
    excluded_domains = I(as.character(settings$excluded_domains)),
    outdated_time_zones = outdated_time_zones(con)
  )
}

# NULL if there was none. A run without an owner is over, whatever its row says.
last_run <- function(con, active) {
  run <- as.list(db_query(con, "
    SELECT state, stop_reason AS reason, mode, started_at, finished_at, work_completed,
           work_failed, (SELECT count(*) FROM sync_requests q WHERE q.run_id = r.run_id) AS requests
    FROM sync_runs r ORDER BY run_id DESC LIMIT 1"))
  if (length(run$state) == 0) {
    return(NULL)
  }
  if (run$state == "running" && !active) {
    run$state <- "interrupted"
    run$reason <- "restart"
  }
  run
}

# One row for each kind of data that is read by day. Days that are not mentioned were never
# asked for.
domain_coverage <- function(view) {
  refused <- blocked_operations(view$con)
  rows <- lapply(WINDOW_OPERATIONS, function(operation) {
    found <- db_query(view$con, "
      SELECT max(completed_at) AS last_read_at,
             max(CASE WHEN completed_at IS NOT NULL THEN local_date END) AS newest_day_read,
             count(completed_at) AS days_complete,
             count(CASE WHEN records = 0 THEN 1 END) AS days_empty,
             count(CASE WHEN completed_at IS NULL AND outcome = 'partial' THEN 1 END)
               AS days_partial,
             count(CASE WHEN completed_at IS NULL AND outcome = 'failed' THEN 1 END) AS days_failed
      FROM sync_coverage WHERE source_id = ? AND operation = ?", view$source_id, operation)
    open <- db_query(view$con, "
      SELECT count(*) AS n FROM sync_work WHERE source_id = ? AND operation = ?
        AND kind = 'window' AND state IN ('pending', 'running')", view$source_id, operation)$n
    data.frame(
      operation = operation, found, windows_open = open,
      days_overdue = length(overdue_days(view, operation)), refused = operation %in% refused,
      availability = availability(view, operation, operation %in% refused)
    )
  })
  do.call(rbind, rows)
}

# Only the owner excludes. A failure that will be tried again is not a refusal. Whatever it is, what
# was stored stays.
availability <- function(view, operation, refused) {
  if (!operation %in% enabled_operations(view$settings)) {
    return("excluded")
  }
  if (refused) {
    return("refused")
  }
  waiting <- db_query(
    view$con, "SELECT 1 FROM sync_work WHERE source_id = ? AND operation = ? AND kind = 'window'
                 AND workload = 'incremental' AND reason IN ('provider_unavailable', 'rate_limited')
                 AND (state = 'pending' AND attempts > 0 OR state = 'failed') LIMIT 1",
    view$source_id, operation
  )
  if (nrow(waiting) > 0) "temporarily_unavailable" else "available"
}

backfill_progress <- function(view) {
  start <- view$settings$history_start
  if (is.null(start)) {
    return(list(state = "not_configured", history_start = NA_character_, days_total = 0L,
                days_done = 0L))
  }
  wanted <- intersect(WINDOW_OPERATIONS, enabled_operations(view$settings))
  # Nothing that is wanted is missing if only data without days is wanted.
  progress <- vapply(wanted, function(operation) {
    last <- add_days(lookback_start(view, operation), -1)
    done <- db_query(
      view$con, "SELECT count(*) AS n FROM sync_coverage WHERE source_id = ? AND operation = ?
                   AND local_date BETWEEN ? AND ? AND completed_on > local_date",
      view$source_id, operation, start, last
    )$n
    total <- max(0L, as.integer(as.Date(last) - as.Date(start)) + 1L)
    c(total, done, length(missing_days(view, operation)))
  }, c(0, 0, 0))
  if (length(wanted) == 0) progress <- matrix(0, 3, 1)
  total <- sum(progress[1, ])
  done <- sum(progress[2, ])
  open <- nrow(db_query(
    view$con, "SELECT 1 FROM sync_work WHERE kind = 'window' AND workload = 'backfill'
                 AND state IN ('pending', 'running') LIMIT 1"
  ))
  state <- if (done == total) {
    "complete"
  } else if (sum(progress[3, ]) == 0 && open == 0) {
    # What is missing has failed or is too much for one day.
    "incomplete"
  } else if (done == 0 && open == 0) {
    "not_started"
  } else {
    "in_progress"
  }
  list(state = state, history_start = start, days_total = total, days_done = done)
}

activity_counts <- function(view) {
  counts <- as.list(db_query(view$con, "
    SELECT count(*) AS stored,
      count((SELECT 1 FROM raw_records r WHERE r.source_id = o.source_id
             AND r.operation = 'activity_detail' AND r.identity_key = o.identity_key))
        AS with_detail,
      count((SELECT 1 FROM raw_records r WHERE r.source_id = o.source_id
             AND r.operation = 'original_file' AND r.identity_key = o.identity_key)) AS with_file,
      count((SELECT 1 FROM sync_work w WHERE w.source_id = o.source_id
             AND w.operation = 'original_file' AND w.identity_key = o.identity_key
             AND w.kind = 'recording' AND w.state = 'failed' AND w.reason = 'not_found'
             LIMIT 1)) AS without_file
    FROM core_observations o WHERE o.source_id = ? AND o.domain = 'activity'", view$source_id))
  refused <- blocked_operations(view$con)
  labels <- c(activity_detail = "details", original_file = "files")
  for (operation in names(labels)) {
    counts[[paste0(labels[[operation]], "_overdue")]] <- db_query(
      view$con, paste("SELECT count(*) AS n", DUE_ACTIVITIES), operation, view$source_id,
      reconcile_before(view, operation)
    )$n
    counts[[paste0(labels[[operation]], "_refused")]] <- operation %in% refused
  }
  counts
}

recording_counts <- function(con) {
  found <- db_query(con, "SELECT outcome, outdated FROM core_recording_states")
  kinds <- c(
    "verified", "partially_verified", "review_required", "conflict", "unsupported", "unchecked"
  )
  counts <- lapply(stats::setNames(nm = kinds), function(kind) sum(found$outcome == kind))
  c(counts, outdated = sum(found$outdated))
}

# Observations that do not say what the provider said last: the interpretation failed, or the
# newest answer cannot be used, so that an earlier one is still in use.
outdated_interpretations <- function(con) {
  db_query(con, "
    SELECT count(*) AS n FROM (
      SELECT o.observation_id FROM sync_work w
      -- An activity has one item, named after the list, also if only its detail is stored.
      JOIN raw_records r ON r.source_id = w.source_id AND r.identity_key = w.identity_key
        AND (r.operation = w.operation OR
             (r.operation = 'activity_detail' AND w.operation = 'activity_list'))
      JOIN core_observations o ON o.source_id = r.source_id AND o.domain = r.domain
        AND o.identity_key = r.identity_key
      WHERE w.kind = 'interpret' AND w.state IN ('pending', 'running', 'failed', 'review')
      UNION
      SELECT o.observation_id FROM raw_validations a
      JOIN raw_record_revisions v USING (raw_revision_id)
      JOIN raw_records r ON r.raw_record_id = v.raw_record_id
        AND r.current_revision_id = v.raw_revision_id
      JOIN core_observations o USING (source_id, domain, identity_key)
      -- The first condition is only there for the index of problems.
      WHERE a.outcome <> 'valid' AND a.outcome = 'quarantined' AND r.operation <> 'original_file'
        AND a.raw_validation_id = (SELECT max(b.raw_validation_id) FROM raw_validations b
                                   WHERE b.raw_revision_id = a.raw_revision_id))")$n
}

# Records that several complete later reads did not have, and that no read has shown since.
absent_records <- function(con, checks) {
  db_query(con, "
    SELECT a.raw_record_id, count(*) AS checks FROM sync_absence_checks a
    WHERE a.checked_at > (SELECT max(t.retrieved_at_utc) FROM raw_retrievals t
                            JOIN raw_record_revisions v USING (raw_revision_id)
                          WHERE v.raw_record_id = a.raw_record_id)
    GROUP BY a.raw_record_id HAVING count(*) >= ?", checks)
}

budgets_left <- function(con, settings, now) {
  used <- requests_used(con, now)
  rows <- lapply(c(requests = NA, files = "file", tokens = "token"), function(category) {
    if (is.na(category)) used else used[used$category == category, ]
  })
  left <- function(kind, period) {
    max(0, settings[[paste(period, kind, sep = "_")]] - sum(rows[[kind]][[period]]))
  }
  do.call(rbind, lapply(names(rows), function(kind) {
    data.frame(
      category = kind, hour_left = left(kind, "hour"), hour_limit = settings[[paste0(
        "hour_", kind
      )]],
      day_left = left(kind, "day"), day_limit = settings[[paste0("day_", kind)]]
    )
  }))
}
