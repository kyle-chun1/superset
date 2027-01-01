# A lock that belongs to this process and that the operating system removes when the process
# ends, for whatever reason. It is SQLite's own lock on an empty file, so it needs no other
# package. It holds while R waits for an answer or is suspended, and does not depend on a clock.
#
# Returns a function that releases it, or NULL if another process has it. Like the database, the
# file must be on a local disk.
take_process_lock <- function(path) {
  old_mask <- Sys.umask("077")
  on.exit(Sys.umask(old_mask))
  con <- DBI::dbConnect(
    RSQLite::SQLite(), path, loadable.extensions = FALSE, synchronous = NULL
  )
  taken <- FALSE
  on.exit(if (!taken) DBI::dbDisconnect(con), add = TRUE)
  # Processes that start together refuse each other for a moment. Without waiting, all would lose.
  RSQLite::sqliteSetBusyHandler(con, 1000L)
  tryCatch(
    {
      DBI::dbExecute(con, "BEGIN EXCLUSIVE")
      taken <- TRUE
    },
    error = function(e) if (!is_database_busy(e)) database_abort("The lock file is not usable")
  )
  if (taken) {
    function() {
      DBI::dbExecute(con, "ROLLBACK")
      DBI::dbDisconnect(con)
    }
  }
}
