# Every failure on the way to storage has one of these codes and a fixed text.
# Between Garmin's answer and the storage allowlist, an error must never carry a
# value, a field name or a library's message, because any of them could be private.
INGEST_ERRORS <- list(
  invalid_input = "The answer is not valid or safe JSON.",
  input_too_large = "The answer is larger or deeper than allowed.",
  invalid_argument = "An argument is not valid.",
  definition_invalid = "A definition file is missing or invalid.",
  definition_changed = "A definition that was already used has changed. Add a new version.",
  policy_revoked = "The storage policy allows a field that was removed from history.",
  time_zones_missing = "R has no usable time zone tables on this computer.",
  unsupported_value = "A value cannot be written without loss.",
  recording_invalid = "The decoder returned something that is not allowed.",
  payload_damaged = "A stored record does not match its hash.",
  block_damaged = "A stored block is damaged or has an unknown format.",
  stale_input = "The source records kept changing. Nothing was saved.",
  batch_not_running = "The batch is not running.",
  batch_already_running = "Another batch of this kind is running.",
  database_busy = "The database stayed busy. Nothing was saved.",
  database_failure = "The database refused the change. Nothing was saved."
)

ingest_abort <- function(code) {
  stop(structure(
    class = c(paste0("ingest_", code), "ingest_error", "error", "condition"),
    list(message = INGEST_ERRORS[[code]], call = NULL, code = code)
  ))
}

# Run a whole write transaction, at most three times if the database is busy, and
# replace any unexpected error by a fixed one.
#
# A connection can carry a `write_guard`. It runs first, under the write lock, and stops every
# change by a synchronization that is no longer the owner (see R/sync/coordinator.R).
ingest_transaction <- function(con, fn) {
  guard <- attr(con, "write_guard")
  guarded <- if (is.null(guard)) {
    fn
  } else {
    function() {
      guard()
      fn()
    }
  }
  tryCatch(
    with_transaction(con, guarded, attempts = 3L),
    error = function(e) {
      if (inherits(e, c("ingest_error", "sync_stop", "maintenance_error"))) stop(e)
      ingest_abort(if (is_database_busy(e)) "database_busy" else "database_failure")
    }
  )
}
