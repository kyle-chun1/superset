# Forward-only, versioned schema migrations.
#
# Files are named NNNN_description.sql and numbered from 0001 without gaps.
# Statements are separated by a line containing exactly "--> statement". An
# explicit separator is used because splitting on ";" breaks on triggers and
# string literals.

STATEMENT_SEPARATOR <- "--> statement"

read_migrations <- function(dir) {
  files <- sort(list.files(dir, pattern = "\\.sql$"))
  if (length(files) == 0) {
    stop("No migrations found")
  }
  if (!all(grepl("^[0-9]{4}_[a-z0-9_]+\\.sql$", files))) {
    stop("Migration files must be named NNNN_description.sql")
  }
  versions <- as.integer(substr(files, 1, 4))
  if (!identical(versions, seq_along(files))) {
    stop("Migration versions must run from 0001 without gaps or duplicates")
  }
  data.frame(
    version = versions,
    name = sub("\\.sql$", "", files),
    path = file.path(dir, files),
    checksum = unname(tools::md5sum(file.path(dir, files)))
  )
}

split_statements <- function(path) {
  lines <- readLines(path, warn = FALSE)
  group <- cumsum(trimws(lines) == STATEMENT_SEPARATOR)
  lines[trimws(lines) == STATEMENT_SEPARATOR] <- ""
  statements <- trimws(vapply(split(lines, group), paste, "", collapse = "\n"))
  unname(statements[nzchar(statements)])
}

applied_migrations <- function(con) {
  if (!DBI::dbExistsTable(con, "schema_migrations")) {
    return(data.frame(version = integer(), name = character(), checksum = character()))
  }
  DBI::dbGetQuery(
    con, "SELECT version, name, checksum FROM schema_migrations ORDER BY version"
  )
}

# Returns the migrations still to apply. Stops if the database's history does
# not match the files: a changed or unknown migration means the schema is not
# what this code expects.
pending_migrations <- function(con, migrations) {
  applied <- applied_migrations(con)
  known <- match(applied$version, migrations$version)
  if (anyNA(known)) {
    stop("Database has migrations that this version of Superset does not know")
  }
  if (!identical(applied$checksum, migrations$checksum[known])) {
    stop("An applied migration file has changed since it was applied")
  }
  migrations[!migrations$version %in% applied$version, ]
}

migrate_database <- function(con, dir) {
  migrations <- read_migrations(dir)
  DBI::dbExecute(con, "
    CREATE TABLE IF NOT EXISTS schema_migrations (
      version    INTEGER PRIMARY KEY,
      name       TEXT NOT NULL,
      checksum   TEXT NOT NULL,
      applied_at TEXT NOT NULL
    ) STRICT")

  pending <- pending_migrations(con, migrations)
  if (nrow(pending) > 0 && nrow(applied_migrations(con)) > 0) {
    copy_before_migration(con)
  }
  for (i in seq_len(nrow(pending))) {
    apply_migration(con, pending[i, ])
  }
  invisible(pending$name)
}

apply_migration <- function(con, migration) {
  tryCatch(
    with_transaction(con, function() {
      # Another process may have applied it while this one waited for the lock.
      if (migration$version %in% applied_migrations(con)$version) {
        return(invisible())
      }
      before <- table_row_counts(con)
      for (statement in split_statements(migration$path)) {
        execute_statement(con, statement)
      }
      # A migration that removes or moves rows needs its own review, and then a
      # way to say so here. None does yet.
      if (!identical(table_row_counts(con)[names(before)], before)) {
        stop("Migration changes the number of rows in an existing table")
      }
      check_integrity(con)
      DBI::dbExecute(
        con,
        "INSERT INTO schema_migrations (version, name, checksum, applied_at)
         VALUES (?, ?, ?, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))",
        params = list(migration$version, migration$name, migration$checksum)
      )
    }),
    error = function(e) {
      stop("Migration ", migration$name, " failed: ", conditionMessage(e), call. = FALSE)
    }
  )
}

# RSQLite only warns when a string holds more than one statement and then drops
# the rest, so warnings must be fatal here. A migration that ends the
# transaction itself would defeat rollback, so that is fatal too.
execute_statement <- function(con, statement) {
  withCallingHandlers(
    DBI::dbExecute(con, statement),
    warning = function(w) stop(conditionMessage(w), call. = FALSE)
  )
  if (!RSQLite::sqliteIsTransacting(con)) {
    stop("Migrations must not contain transaction control statements")
  }
}
