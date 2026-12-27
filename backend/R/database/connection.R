# SQLite connection handling. All connections go through with_database(), which
# guarantees the same settings on every connection and always disconnects.

BUSY_TIMEOUT_MS <- 5000L

# `create = FALSE` makes a missing file an error. Without it SQLite would
# silently create an empty database, hiding a lost or misconfigured file.
open_database <- function(path, create = FALSE) {
  if (create) {
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0700")
    # New files hold personal health data. SQLite gives the WAL file the same mode.
    old_mask <- Sys.umask("077")
    on.exit(Sys.umask(old_mask))
  } else if (!file.exists(path)) {
    stop("Database file does not exist")
  }

  con <- DBI::dbConnect(
    RSQLite::SQLite(),
    path,
    flags = if (create) RSQLite::SQLITE_RWC else RSQLite::SQLITE_RW,
    loadable.extensions = FALSE,
    synchronous = NULL
  )
  ready <- FALSE
  on.exit(if (!ready) DBI::dbDisconnect(con), add = TRUE)

  RSQLite::sqliteSetBusyHandler(con, BUSY_TIMEOUT_MS)
  # RSQLite defaults to synchronous = "off", which risks corruption on power
  # loss, and only warns if it cannot change the mode. Durability matters more
  # than write speed here, so set it explicitly and let a failure stop us.
  DBI::dbExecute(con, "PRAGMA synchronous = FULL")
  DBI::dbExecute(con, "PRAGMA foreign_keys = ON")
  if (create) {
    # WAL is stored in the file, so it only needs setting at initialization.
    # SQLite keeps its previous mode where WAL is unsupported.
    DBI::dbGetQuery(con, "PRAGMA journal_mode = WAL")
  }
  verify_settings(con)

  ready <- TRUE
  con
}

# SQLite ignores a setting it cannot apply, so each one is read back.
verify_settings <- function(con) {
  required <- list(
    journal_mode = "wal", synchronous = 2, foreign_keys = 1, busy_timeout = BUSY_TIMEOUT_MS
  )
  for (name in names(required)) {
    if (DBI::dbGetQuery(con, paste("PRAGMA", name))[[1]] != required[[name]]) {
      stop("SQLite did not accept the required setting ", name)
    }
  }
}

with_database <- function(path, fn, create = FALSE) {
  con <- open_database(path, create = create)
  on.exit(DBI::dbDisconnect(con))
  fn(con)
}

# Run fn() in a write transaction: commit on success, roll back on any error.
# IMMEDIATE takes the write lock up front, so two writers queue instead of
# failing halfway through. Another writer can still hold the lock for longer than
# the busy timeout. Then the whole transaction is tried again, up to `attempts`.
with_transaction <- function(con, fn, attempts = 1L) {
  repeat {
    attempts <- attempts - 1L
    result <- tryCatch(list(value = run_transaction(con, fn)), error = identity)
    if (!inherits(result, "error")) {
      return(result$value)
    }
    if (attempts < 1L || !is_database_busy(result)) {
      stop(result)
    }
  }
}

is_database_busy <- function(error) {
  grepl("database (table )?is locked", conditionMessage(error))
}

run_transaction <- function(con, fn) {
  DBI::dbExecute(con, "BEGIN IMMEDIATE")
  committed <- FALSE
  on.exit(
    if (!committed && RSQLite::sqliteIsTransacting(con)) {
      DBI::dbExecute(con, "ROLLBACK")
    }
  )
  result <- fn()
  DBI::dbExecute(con, "COMMIT")
  committed <- TRUE
  result
}

# One statement with positional parameters. RSQLite stores NaN as NULL without a
# message, and SQLite accepts infinity, so a failed calculation would look like a
# missing value. Both are refused here. NA means "missing" and becomes NULL.
db_query <- function(con, sql, ...) {
  DBI::dbGetQuery(con, sql, params = checked_parameters(...))
}

db_execute <- function(con, sql, ...) {
  DBI::dbExecute(con, sql, params = checked_parameters(...))
}

checked_parameters <- function(...) {
  params <- unname(list(...))
  usable <- vapply(params, function(value) {
    is.atomic(value) && length(value) == 1 && !is.nan(value) && !is.infinite(value)
  }, logical(1))
  if (!all(usable)) {
    stop("A database parameter is not a single finite value")
  }
  if (length(params) > 0) params
}

utc_now <- function() format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
