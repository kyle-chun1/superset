# Batches: one bounded read of one operation. A batch starts as "running" and ends
# in exactly one final state. A retry is a new batch.

# Adapter reasons, adapter failure categories, and Superset's own.
BATCH_STOP_REASONS <- c(
  "no_progress", "record_limit", "page_limit", names(GARMIN_ERRORS),
  "invalid_input", "input_too_large", "database_busy", "database_failure",
  "owner_request", "restart", "budget", "cooldown", "deadline"
)

ensure_source <- function(con, source_key, kind = "provider") {
  db_execute(
    con, "INSERT INTO meta_sources (source_key, kind, created_at) VALUES (?, ?, ?)
          ON CONFLICT (source_key) DO NOTHING", source_key, kind, utc_now()
  )
  db_query(con, "SELECT source_id FROM meta_sources WHERE source_key = ?", source_key)$source_id
}

# `start` and `end` are local dates, or both missing for single activities. `work_id` names the
# item of a synchronization that the batch belongs to.
start_batch <- function(con, source_id, operation, start = NA_character_, end = NA_character_,
                        work_id = NA_integer_) {
  if (!operation %in% c(names(RAW_OPERATIONS), RECORDING_OPERATION)) {
    ingest_abort("invalid_argument")
  }
  ingest_transaction(con, function() {
    running <- db_query(
      con, "SELECT 1 FROM meta_ingestion_batches
            WHERE source_id = ? AND operation = ? AND state = 'running'", source_id, operation
    )
    if (nrow(running) > 0) {
      ingest_abort("batch_already_running")
    }
    now <- utc_now()
    db_query(
      con, "INSERT INTO meta_ingestion_batches
              (source_id, operation, window_start, window_end, state, started_at, last_progress_at,
               sync_work_id)
            VALUES (?, ?, ?, ?, 'running', ?, ?, ?) RETURNING batch_id",
      source_id, operation, start, end, now, now, work_id
    )$batch_id
  })
}

# "complete" means that everything was read. An empty answer is a page too. "partial"
# and "failed" differ in whether any page was saved.
finish_batch <- function(con, batch_id, state, reason = NA_character_) {
  ingest_transaction(con, function() close_batch(con, batch_id, state, reason))
  invisible()
}

# The same inside a transaction, so that a last page and the end are saved together.
close_batch <- function(con, batch_id, state, reason = NA_character_) {
  explained <- if (state == "complete") is.na(reason) else reason %in% BATCH_STOP_REASONS
  batch <- running_batch(con, batch_id)
  if (!state %in% c("complete", "partial", "failed", "cancelled") || !explained ||
        (state %in% c("complete", "partial") && batch$pages_committed == 0) ||
        (state == "failed" && batch$pages_committed > 0)) {
    ingest_abort("invalid_argument")
  }
  db_execute(
    con, "UPDATE meta_ingestion_batches SET state = ?, stop_reason = ?, finished_at = ?
          WHERE batch_id = ?", state, reason, utc_now(), batch_id
  )
}

# After a restart of the only writer, whatever still runs was cut off.
interrupt_batches <- function(con) {
  ingest_transaction(con, function() {
    db_execute(
      con, "UPDATE meta_ingestion_batches
            SET state = 'interrupted', stop_reason = 'restart', finished_at = ?
            WHERE state = 'running'", utc_now()
    )
  })
}

running_batch <- function(con, batch_id) {
  batch <- db_query(
    con, "SELECT * FROM meta_ingestion_batches WHERE batch_id = ? AND state = 'running'", batch_id
  )
  if (nrow(batch) != 1) {
    ingest_abort("batch_not_running")
  }
  batch
}
