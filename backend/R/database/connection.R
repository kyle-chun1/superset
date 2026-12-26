# SQLite connection handling. All connections go through with_database(), which
# guarantees the same settings on every connection and always disconnects.

BUSY_TIMEOUT_MS <- 5000L

# `create = FALSE` makes a missing file an error. Without it SQLite would
# silently create an empty database, hiding a lost or misconfigured file.
open_database <- function(path, create = FALSE) {
  if (create) {
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0700")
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
  on.exit(if (!ready) DBI::dbDisconnect(con))

  RSQLite::sqliteSetBusyHandler(con, BUSY_TIMEOUT_MS)
  # RSQLite defaults to synchronous = "off", which risks corruption on power
  # loss, and only warns if it cannot change the mode. Durability matters more
  # than write speed here, so set it explicitly and let a failure stop us.
  DBI::dbExecute(con, "PRAGMA synchronous = FULL")
  DBI::dbExecute(con, "PRAGMA foreign_keys = ON")
  if (DBI::dbGetQuery(con, "PRAGMA foreign_keys")[[1]] != 1) {
    stop("SQLite foreign key enforcement is unavailable")
  }
  if (create) {
    # WAL is stored in the file, so it only needs setting at initialization.
    # SQLite keeps its previous mode where WAL is unsupported.
    DBI::dbGetQuery(con, "PRAGMA journal_mode = WAL")
  }

  ready <- TRUE
  con
}

with_database <- function(path, fn, create = FALSE) {
  con <- open_database(path, create = create)
  on.exit(DBI::dbDisconnect(con))
  fn(con)
}

# Run fn() in a write transaction: commit on success, roll back on any error.
# IMMEDIATE takes the write lock up front, so two writers queue instead of
# failing halfway through.
with_transaction <- function(con, fn) {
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
