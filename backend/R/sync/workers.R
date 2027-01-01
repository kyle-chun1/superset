# The four kinds of work. Each worker reads and saves through the functions that existed before.
# What follows from an answer (its place in the window, coverage, new items and the end of the
# item) is saved in the same transaction as the answer. So after an interruption either all of
# it has happened or none.

SYNC_PAGE_SIZE <- 20L
# A window with more records is divided.
SYNC_WINDOW_RECORDS <- 200L

# Nothing can be decoded on this computer at present.
DECODER_MISSING <- c("decoder_unavailable", "isolation_unavailable")
# What may pass by itself. Everything else would only fail again.
TEMPORARY_REASONS <- c(GARMIN_RETRYABLE, "authentication_failed", "database_busy", "decoder_failed",
                       DECODER_MISSING)
# The provider said no. Other lasting problems are for the owner to look at.
REFUSED_REASONS <- c("authorization_denied", "invalid_request", "not_found")
# Problems of this installation and not of one item.
SYSTEMIC_REASONS <- c(
  "database_failure", "definition_changed", "definition_invalid", "invalid_argument",
  "batch_already_running", "batch_not_running", "recording_invalid"
)
# After so many failures in a row that may pass, the provider is left alone for now.
FAILURES_IN_A_ROW <- 3L

do_work <- function(sync, work) {
  con <- sync$con
  sync$work <- work
  sync$batch_id <- NULL
  ingest_transaction(con, function() start_work(sync, work))
  worker <- switch(work$kind,
    window = read_window, detail = read_detail, recording = read_recording,
    interpret = interpret_work
  )
  tryCatch(
    worker(sync, work),
    garmin_error = function(e) work_failed(sync, e$category),
    ingest_error = function(e) work_failed(sync, e$code),
    sync_stop = function(e) work_stopped(sync, e)
  )
  now <- work_now(sync)
  if (now$kind != "interpret") note_refusal(sync, now$operation, now$state, now$reason)
  if (now$kind == "window" && now$state == "completed") {
    sync$days_read[[now$operation]] <- c(
      sync$days_read[[now$operation]], days_between(now$window_start, now$window_end)
    )
  }
  sync$completed <- sync$completed + (now$state == "completed")
  # An item that was only put back for now counts too, and one that was released does not.
  sync$failed <- sync$failed + (
    now$state %in% c("failed", "review", "pending") && !is.na(now$reason)
  )
  if (sync$failures >= FAILURES_IN_A_ROW) sync_stop("provider_unavailable")
}

# The execution ends or cannot do this item now. That is not the fault of the item.
work_stopped <- function(sync, stop_condition) {
  reason <- stop_condition$reason
  if (reason == "lease_lost") stop(stop_condition)
  ingest_transaction(sync$con, function() {
    close_open_batch(sync, reason)
    if (reason == "suppressed") {
      finish_work(sync, sync$work$work_id, "cancelled", reason)
      return()
    }
    now <- work_now(sync)
    if (now$kind == "window" && now$next_offset > 0) mark_coverage(sync, now, "partial", reason)
    release_work(sync, now$work_id)
  })
  # Without files there can still be other work.
  only_this <- reason == "suppressed" || identical(stop_condition$category, "file")
  if (!only_this) stop(stop_condition)
}

work_failed <- function(sync, reason) {
  ingest_transaction(sync$con, function() {
    now <- work_now(sync)
    close_open_batch(sync, reason)
    if (now$kind == "window") {
      if (reason == "response_too_large") {
        return(divide_window(sync, now, reason))
      }
      mark_coverage(sync, now, if (now$next_offset > 0) "partial" else "failed", reason)
    }
    if (reason %in% setdiff(c(TEMPORARY_REASONS, SYSTEMIC_REASONS), "recording_invalid")) {
      postpone_work(sync, now, reason)
    } else {
      finish_work(
        sync, now$work_id, if (reason %in% REFUSED_REASONS) "failed" else "review", reason
      )
    }
  })
  if (reason %in% SYSTEMIC_REASONS) sync_stop(reason)
}

# The item as it is stored now: a saved page has moved it on.
work_now <- function(sync) {
  as.list(db_query(sync$con, "SELECT * FROM sync_work WHERE work_id = ?", sync$work$work_id))
}

open_batch <- function(sync, work) {
  sync$batch_id <- start_batch(
    sync$con, sync$source_id, work$operation, work$window_start, work$window_end, work$work_id
  )
}

close_open_batch <- function(sync, reason) {
  if (is.null(sync$batch_id)) {
    return(invisible())
  }
  batch <- db_query(
    sync$con, "SELECT pages_committed, state FROM meta_ingestion_batches WHERE batch_id = ?",
    sync$batch_id
  )
  if (batch$state == "running") {
    # Something the owner has deleted is not asked for.
    if (reason == "suppressed") {
      return(close_batch(sync$con, sync$batch_id, "cancelled", "owner_request"))
    }
    state <- if (batch$pages_committed > 0) "partial" else "failed"
    known <- reason %in% BATCH_STOP_REASONS
    close_batch(sync$con, sync$batch_id, state, if (known) reason else "invalid_input")
  }
}

# The unparsed answer to one read, or NULL for "no data". `request` is operation, path and query.
provider_text <- function(sync, request) {
  call_provider(sync, "json", function(client) {
    garmin_json_text(do.call(client$once, request), request[[1]])
  })
}

# ---- A window ----------------------------------------------------------------------------

read_window <- function(sync, work) {
  con <- sync$con
  operation <- work$operation
  paged <- operation == "activity_list"
  if (work$next_offset > 0 && !pages_intact(con, work$work_id)) work$next_offset <- 0L
  sync$first_day <- if (work$next_offset == 0) {
    local_day(sync$clock)
  } else {
    # Begun in an earlier execution, perhaps before midnight.
    began <- as.POSIXct(work$created_at, "UTC", format = "%Y-%m-%dT%H:%M:%SZ")
    local_day(list(now = function() as.numeric(began)))
  }
  if (work$next_offset == 0) {
    # An attempt that starts over does not count what an earlier one has read.
    ingest_transaction(con, function() {
      db_execute(
        con, "UPDATE meta_ingestion_batches SET sync_work_id = NULL WHERE sync_work_id = ?",
        work$work_id
      )
      db_execute(con, "UPDATE sync_work SET next_offset = 0 WHERE work_id = ?", work$work_id)
    })
  }
  open_batch(sync, work)
  range <- list(start = work$window_start, end = work$window_end)
  repeat {
    request <- garmin_range_request(operation, range, work$next_offset, SYNC_PAGE_SIZE)
    text <- provider_text(sync, request)
    ingest_page(
      con, sync$rules, sync$batch_id, text, utc_text(sync$clock$now()),
      then = function(records, counts) save_window_page(sync, work, records, counts, paged)
    )
    work <- work_now(sync)
    if (work$state != "running") break
  }
}

# Are the pages that an earlier execution has saved still what they were? The coverage is counted
# from them. If not, the window is read from its start again, which also replaces what is damaged.
pages_intact <- function(con, work_id) {
  saved <- db_query(
    con, "SELECT DISTINCT raw_revision_id AS id FROM raw_retrievals
            JOIN meta_ingestion_batches USING (batch_id) WHERE sync_work_id = ?", work_id
  )$id
  all(vapply(saved, function(id) payload_intact(con, id), TRUE))
}

# Only an empty page proves the end of a list with pages, because Garmin may send fewer records
# than asked for.
save_window_page <- function(sync, work, records, counts, paged) {
  received <- counts$records_received
  if (paged && received > SYNC_PAGE_SIZE) ingest_abort("invalid_input")
  db_execute(
    sync$con, "UPDATE sync_work SET next_offset = next_offset + ?, updated_at = ?
               WHERE work_id = ?", received, utc_text(sync$clock$now()), work$work_id
  )
  if (received > 0) {
    if (work$operation == "activity_list") follow_activities(sync, work, records)
    interpret_later(sync, work)
  }
  if (!paged || received == 0) {
    close_batch(sync$con, sync$batch_id, "complete")
    mark_coverage(sync, work, "complete")
    if (work$workload == "reconciliation") save_absences(sync, work)
    finish_work(sync, work$work_id, "completed")
  } else if (all(records$status == "repeated")) {
    divide_window(sync, work, "no_progress")
  } else if (work$next_offset + received >= SYNC_WINDOW_RECORDS) {
    divide_window(sync, work, "page_limit")
  }
}

# Too much for one window: read its two halves instead. Each half is shorter, so this ends at
# single days. A day that is still too much stays incomplete and is shown to the owner.
divide_window <- function(sync, work, reason) {
  close_open_batch(sync, reason)
  mark_coverage(sync, work, "partial", reason)
  days <- as.integer(as.Date(work$window_end) - as.Date(work$window_start)) + 1L
  if (days == 1L) {
    return(finish_work(sync, work$work_id, "review", reason))
  }
  middle <- add_days(work$window_start, days %/% 2L - 1L)
  finish_work(sync, work$work_id, "cancelled", "divided")
  add_window(sync, work$operation, c(add_days(middle, 1), work$window_end), work$workload, TRUE)
  add_window(sync, work$operation, c(work$window_start, middle), work$workload, TRUE)
}

# ---- Coverage ----------------------------------------------------------------------------

# Where each kind of record states its local day.
DAY_PATHS <- c(
  activity_list = "$.startTimeLocal", daily_summary = "$.calendarDate",
  sleep_daily = "$.calendarDate", hrv_daily = "$.calendarDate", weight = "$.calendarDate"
)

# Note the result for each day of the window. A later failure never takes back that a day was
# once read completely. A day is only called empty if every record of this read has its place.
mark_coverage <- function(sync, work, outcome, reason = NA_character_) {
  now <- utc_text(sync$clock$now())
  complete <- outcome == "complete"
  db_execute(
    sync$con, "
    WITH RECURSIVE days (day) AS (
      SELECT ?1 UNION ALL SELECT date(day, '+1 day') FROM days WHERE day < ?2
    ), read (day, records) AS (
      SELECT substr(json_extract(v.payload, ?3), 1, 10), count(DISTINCT v.raw_record_id)
      FROM meta_ingestion_batches b
      JOIN raw_retrievals t USING (batch_id) JOIN raw_record_revisions v USING (raw_revision_id)
      WHERE b.sync_work_id = ?4 AND ?5 = 'complete' GROUP BY 1
    ), somewhere (records) AS (
      SELECT (SELECT coalesce(sum(records), 0) FROM read
              WHERE day IS NULL OR day NOT IN (SELECT day FROM days)) +
             (SELECT coalesce(sum(records_suppressed), 0) FROM meta_ingestion_batches
              WHERE sync_work_id = ?4)
    )
    INSERT INTO sync_coverage
      (source_id, operation, local_date, completed_at, completed_on, records, attempted_at,
       outcome, reason)
    SELECT ?6, ?7, days.day, ?8, ?9,
           CASE WHEN ?5 <> 'complete' THEN NULL WHEN read.records > 0 THEN read.records
                WHEN somewhere.records = 0 THEN 0 END,
           ?10, ?5, ?11
    FROM days CROSS JOIN somewhere LEFT JOIN read ON read.day = days.day WHERE true
    ON CONFLICT DO UPDATE SET
      completed_at = coalesce(excluded.completed_at, completed_at),
      completed_on = coalesce(excluded.completed_on, completed_on),
      records = iif(excluded.completed_at IS NULL, records, excluded.records),
      attempted_at = excluded.attempted_at, outcome = excluded.outcome, reason = excluded.reason",
    work$window_start, work$window_end, DAY_PATHS[[work$operation]], work$work_id, outcome,
    sync$source_id, work$operation, if (complete) now else NA_character_,
    if (complete) sync$first_day else NA_character_, now, reason
  )
}

# After a complete read of the past: which stored records of these days were not in it? Only a
# window that was read in one go says anything, and only if every record in it had an identity.
save_absences <- function(sync, work) {
  con <- sync$con
  batches <- db_query(
    con, "SELECT batch_id FROM meta_ingestion_batches WHERE sync_work_id = ?", work$work_id
  )$batch_id
  unclear <- db_query(
    con, "SELECT 1 FROM raw_retrievals t JOIN raw_record_revisions v USING (raw_revision_id)
            JOIN raw_records r USING (raw_record_id)
          WHERE t.batch_id = ? AND r.identity_key LIKE 'unresolved:%' LIMIT 1", sync$batch_id
  )
  if (!identical(batches, sync$batch_id) || nrow(unclear) > 0) {
    return(invisible())
  }
  absent <- db_query(
    con, "SELECT r.raw_record_id, r.current_revision_id
      FROM raw_records r JOIN raw_record_revisions v ON v.raw_revision_id = r.current_revision_id
      WHERE r.source_id = ?2 AND r.operation = ?3 AND r.identity_key NOT LIKE 'unresolved:%'
        AND CASE WHEN json_valid(v.payload)
              THEN substr(json_extract(v.payload, ?4), 1, 10) BETWEEN ?5 AND ?6 END
        AND NOT EXISTS (SELECT 1 FROM raw_retrievals t
                          JOIN raw_record_revisions s USING (raw_revision_id)
                        WHERE s.raw_record_id = r.raw_record_id AND t.batch_id = ?1)
        AND NOT EXISTS (SELECT 1 FROM meta_deletion_suppressions d
                        WHERE d.source_id = r.source_id AND d.domain = r.domain
                          AND d.identity_key = r.identity_key)",
    sync$batch_id, sync$source_id, work$operation, DAY_PATHS[[work$operation]], work$window_start,
    work$window_end
  )
  for (row in seq_len(nrow(absent))) {
    # The date of a damaged record says nothing.
    if (!payload_intact(con, absent$current_revision_id[row])) next
    db_execute(
      con, "INSERT INTO sync_absence_checks (raw_record_id, batch_id, checked_at)
            VALUES (?, ?, ?) ON CONFLICT DO NOTHING",
      absent$raw_record_id[row], sync$batch_id, utc_text(sync$clock$now())
    )
  }
}

# ---- What follows from an activity ---------------------------------------------------------

# A change of these can mean that there is another recording. A new name or a new estimate of
# calories cannot. This is a reason to look, and no proof that the file has changed.
RECORDING_FIELDS <- list(
  activity_list = paste0("$.", c(
    "startTimeGMT", "duration", "movingDuration", "elapsedDuration", "distance", "lapCount"
  )),
  activity_detail = paste0("$.", c(
    "summaryDTO.startTimeGMT", "summaryDTO.duration", "summaryDTO.movingDuration",
    "summaryDTO.elapsedDuration", "summaryDTO.distance", "metadataDTO.lapCount"
  ))
)

# The detail of an activity that is new or has changed, and its file if there is none yet or
# something changed that belongs to the recording. The file waits for the detail.
follow_activities <- function(sync, work, records) {
  known <- !is.na(records$revision_id) & !startsWith(records$identity_key, "unresolved:")
  for (row in which(known)) {
    key <- records$identity_key[row]
    changed <- records$status[row] == "added"
    detail <- if (changed || !has_record(sync, "activity_detail", key)) {
      add_activity(
        sync, "activity_detail", key, work$workload, work$period_end, reopen = changed
      )
    }
    follow_recording(sync, work, records$revision_id[row], key, changed, detail)
  }
}

follow_recording <- function(sync, work, revision_id, identity_key, changed, detail = NULL) {
  again <- changed && recording_may_differ(sync$con, work$operation, revision_id)
  if (again || !has_record(sync, RECORDING_OPERATION, identity_key) &&
        !entered_by_hand(sync, identity_key)) {
    add_activity(
      sync, RECORDING_OPERATION, identity_key, work$workload, work$period_end,
      depends_on = c(detail, NA_integer_)[1], reopen = again
    )
  }
}

has_record <- function(sync, operation, identity_key) {
  nrow(db_query(
    sync$con, "SELECT 1 FROM raw_records
               WHERE source_id = ? AND operation = ? AND identity_key = ?",
    sync$source_id, operation, identity_key
  )) > 0
}

# Such an activity has no recording.
entered_by_hand <- function(sync, identity_key) {
  nrow(db_query(
    sync$con, "SELECT 1 FROM core_observations o JOIN core_activities a USING (observation_id)
               WHERE o.source_id = ? AND o.identity_key = ? AND a.is_manual = 1",
    sync$source_id, identity_key
  )) > 0
}

# Compared with the revision before, unless this one is an older state that arrived late. If the
# one before is damaged, the same text or the same hash still shows that nothing is new. Else that
# is reason enough to look.
recording_may_differ <- function(con, operation, revision_id) {
  compared <- db_query(
    con, "SELECT v.raw_revision_id AS id, v.payload_sha256 AS hash, v.payload
          FROM raw_record_revisions n JOIN raw_record_revisions v USING (raw_record_id)
          WHERE n.raw_revision_id = ? AND n.arrival = 'in_order' AND v.arrival = 'in_order'
            AND v.revision_number <= n.revision_number
          ORDER BY v.revision_number DESC LIMIT 2", revision_id
  )
  if (nrow(compared) < 2 || anyDuplicated(compared$hash) || anyDuplicated(compared$payload)) {
    return(FALSE)
  }
  if (!payload_intact(con, compared$id[2])) {
    return(TRUE)
  }
  fields <- paste0("json_extract(?, '", RECORDING_FIELDS[[operation]], "')")
  values <- lapply(compared$id, function(id) {
    do.call(db_query, c(
      list(con, paste("SELECT", paste(fields, collapse = ", "))),
      rep(list(stored_payload(con, id)), length(fields))
    ))
  })
  !identical(unname(as.list(values[[1]])), unname(as.list(values[[2]])))
}

# ---- One activity --------------------------------------------------------------------------

read_detail <- function(sync, work) {
  id <- sub("^id:", "", work$identity_key)
  open_batch(sync, work)
  path <- sprintf(GARMIN_OPERATIONS$activity_detail$path, id)
  text <- provider_text(sync, list("activity_detail", path))
  # Garmin has nothing to say about an activity that it lists.
  if (is.null(text)) garmin_abort("invalid_response", "activity_detail")
  ingest_page(
    sync$con, sync$rules, sync$batch_id, text, utc_text(sync$clock$now()),
    then = function(records, counts) {
      if (records$status == "suppressed") {
        close_batch(sync$con, sync$batch_id, "complete")
        return(finish_work(sync, work$work_id, "cancelled", "suppressed"))
      }
      # Another activity than the one that was asked for is not saved at all.
      if (records$identity_key != work$identity_key) ingest_abort("invalid_input")
      follow_recording(
        sync, work, records$revision_id, work$identity_key, records$status == "added", work$work_id
      )
      release_dependents(sync, work$identity_key)
      interpret_later(sync, work)
      close_batch(sync$con, sync$batch_id, "complete")
      finish_work(sync, work$work_id, "completed")
    }
  )
}

# A file that could not be read because the detail had failed can be read now.
release_dependents <- function(sync, identity_key) {
  waiting <- db_query(
    sync$con, "SELECT work_id FROM sync_work WHERE source_id = ? AND kind = 'recording'
                 AND identity_key = ? AND state = 'failed' AND reason = 'dependency_failed'",
    sync$source_id, identity_key
  )$work_id
  for (work_id in waiting) reopen_work(sync, work_id)
}

# One original file: downloaded into a private folder, decoded, and removed in every case.
read_recording <- function(sync, work) {
  if (entered_by_hand(sync, work$identity_key)) {
    return(ingest_transaction(sync$con, function() {
      finish_work(sync, work$work_id, "cancelled", "entered_by_hand")
    }))
  }
  id <- sub("^id:", "", work$identity_key)
  open_batch(sync, work)
  workspace <- open_workspace(sync$base, sync$source_root)
  on.exit(workspace$close())
  call_provider(sync, "file", function(client) {
    garmin_download_file(client, id, file_sink(workspace$file))
  })
  saved <- ingest_original_file(
    sync$con, sync$recording_rules, sync$batch_id, id, workspace$file,
    utc_text(sync$clock$now()), sync$decode, sync$settings$decoder_timeout,
    then = function(status) {
      if (status == "suppressed") {
        close_batch(sync$con, sync$batch_id, "complete")
        return(finish_work(sync, work$work_id, "cancelled", "suppressed"))
      }
      interpret_later(sync, work)
      close_batch(sync$con, sync$batch_id, "complete")
      finish_work(sync, work$work_id, "completed")
    }
  )
  if (saved$status == "refused") {
    # Not the fault of the file. No other one is downloaded, and this one can be read later.
    if (saved$reason %in% DECODER_MISSING) sync$decoder <- FALSE
    work_failed(sync, saved$reason)
  }
}

decoder_ready <- function(sync) {
  if (is.null(sync$decoder)) sync$decoder <- sync$check_decoder()
  sync$decoder
}

# ---- Interpretation ------------------------------------------------------------------------

# Everything a batch has read becomes canonical in a step of its own. If that fails, the answer
# is saved and nothing has to be asked for again.
interpret_later <- function(sync, work) {
  domain <- operation_domain(work$operation)
  if (domain %in% names(CANONICAL_TABLES)) {
    add_work(sync, list(
      kind = "interpret", operation = work$operation, batch_id = sync$batch_id,
      workload = work$workload, period_end = work$period_end
    ))
  }
}

interpret_work <- function(sync, work) {
  con <- sync$con
  recording <- work$operation == RECORDING_OPERATION
  whole_batch <- !is.na(work$batch_id)
  entity <- data.frame(
    source_id = work$source_id, domain = operation_domain(work$operation),
    identity_key = work$identity_key
  )
  observations <- if (!recording) {
    if (whole_batch) {
      normalize_batch(con, sync$rules, work$batch_id)
    } else {
      normalize_entities(con, sync$rules, entity)
    }
  }
  keys <- if (!whole_batch) work$identity_key else batch_keys(con, work$batch_id)
  if (operation_domain(work$operation) != "activity") keys <- character()
  recordings <- interpret_recordings(sync, keys, again = recording)
  ingest_transaction(con, function() {
    settle_interpretations(sync, observations, work)
    settle_interpretations(sync, recordings, work)
    for (key in keys) pursue_recording(sync, key)
    if (work_now(sync)$state == "running") finish_work(sync, work$work_id, "completed")
  })
}

batch_keys <- function(con, batch_id) {
  db_query(
    con, "SELECT DISTINCT r.identity_key FROM raw_retrievals t
            JOIN raw_record_revisions v USING (raw_revision_id)
            JOIN raw_records r USING (raw_record_id)
          WHERE t.batch_id = ? ORDER BY 1", batch_id
  )$identity_key
}

# Recordings of these activities. Reading all blocks of a long one takes time, so it is only done
# if the file, the activity or the rules are new since the last check, or if it is asked for.
interpret_recordings <- function(sync, keys, again = FALSE) {
  waiting <- if (again) {
    recordings_of(sync, keys)
  } else {
    recordings_of(sync, keys, unchecked = TRUE)
  }
  found <- normalize_recording_entities(sync$con, sync$recording_rules, waiting)
  found$domain <- rep(RECORDING_OPERATION, nrow(found))
  found
}

recordings_of <- function(sync, keys = NULL, unchecked = FALSE) {
  found <- db_query(
    sync$con, "SELECT r.source_id, r.identity_key, r.raw_record_id,
        EXISTS (SELECT 1 FROM core_observations o JOIN core_recording_checks k
                  ON k.observation_version_id = o.current_version_id
                WHERE o.source_id = r.source_id AND o.domain = 'activity'
                  AND o.identity_key = r.identity_key
                  AND k.raw_revision_id = r.current_revision_id AND k.rules = ?) AS checked
      FROM raw_records r WHERE r.source_id = ? AND r.operation = 'original_file'
      ORDER BY r.raw_record_id",
    sync$recording_rules$identity$version, sync$source_id
  )
  wanted <- (is.null(keys) | found$identity_key %in% keys) & !(unchecked & found$checked == 1)
  found[wanted, c("source_id", "identity_key", "raw_record_id")]
}

# A failed interpretation leaves the last good one in use. The item that is added here says that
# it is out of date, and does the work again. The item goes when the interpretation succeeds.
settle_interpretations <- function(sync, results, work = NULL) {
  for (row in seq_len(NROW(results))) {
    key <- results$identity_key[row]
    operation <- domain_operation(results$domain[row])
    own <- !is.null(work) && identical(work$identity_key, key) && work$operation == operation
    outcome <- results$outcome[row]
    if (!outcome %in% c("failed", "not_normalized")) {
      if (!own) complete_interpretation(sync, operation, key)
      next
    }
    reason <- results$reason[row]
    if (!own) {
      sync$failed <- sync$failed + 1L
      add_work(sync, list(
        kind = "interpret", operation = operation, identity_key = key,
        workload = if (is.null(work)) "incremental" else work$workload,
        period_end = if (is.null(work)) sync$today else work$period_end,
        state = if (outcome == "failed") "pending" else "review", reason = reason,
        eligible_at = sync$clock$now() + sync$settings$recovery_wait
      ))
    } else if (outcome == "failed") {
      postpone_work(sync, work, reason)
    } else {
      finish_work(sync, work$work_id, "review", reason)
    }
  }
}

# One name for each kind of observation, so that there is one item for it.
domain_operation <- function(domain) {
  if (domain == RECORDING_OPERATION) {
    return(domain)
  }
  domains <- vapply(RAW_OPERATIONS, `[[`, "", "domain")
  names(domains)[domains == domain][1]
}

complete_interpretation <- function(sync, operation, identity_key) {
  db_execute(
    sync$con, "UPDATE sync_work SET state = 'completed', reason = NULL, updated_at = ?
               WHERE source_id = ? AND kind = 'interpret' AND operation = ? AND identity_key = ?
                 AND state IN ('pending', 'failed', 'review')",
    utc_text(sync$clock$now()), sync$source_id, operation, identity_key
  )
}

# A recording that is not accepted: read the detail of the activity once more, then the file
# once more. If that does not settle it, it stays withheld until something new arrives. Each
# activity gets this at most once in the interval in which files are read again anyway.
pursue_recording <- function(sync, identity_key) {
  con <- sync$con
  state <- db_query(
    con, "SELECT s.outcome,
        (SELECT min(k.checked_at) FROM core_recording_checks k
         WHERE k.raw_revision_id = s.newest_revision_id) AS since,
        (SELECT count(*) FROM raw_retrievals t JOIN raw_record_revisions v USING (raw_revision_id)
           JOIN raw_records r USING (raw_record_id)
         WHERE r.source_id = s.source_id AND r.operation = 'original_file'
           AND r.identity_key = s.identity_key AND t.retrieved_at_utc >= ?1) AS downloads,
        (SELECT max(t.retrieved_at_utc) FROM raw_retrievals t
           JOIN raw_record_revisions v USING (raw_revision_id)
           JOIN raw_records r USING (raw_record_id)
         WHERE r.source_id = s.source_id AND r.operation = 'activity_detail'
           AND r.identity_key = s.identity_key) AS detail_read
      FROM core_recording_states s WHERE s.source_id = ?2 AND s.identity_key = ?3",
    reconcile_before(sync, RECORDING_OPERATION), sync$source_id, identity_key
  )
  if (nrow(state) == 0 || !state$outcome %in% c("conflict", "review_required")) {
    return(invisible())
  }
  operation <- if (is.na(state$detail_read) || state$detail_read < state$since) {
    "activity_detail"
  } else if (state$downloads < 2) {
    RECORDING_OPERATION
  }
  if (!is.null(operation)) {
    add_activity(sync, operation, identity_key, "reconciliation", sync$today)
  }
}
