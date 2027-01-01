# A verified copy taken before an existing database is upgraded, for databases without personal
# data and for tests. It is not encrypted, stays on the same disk, and is removed when the upgrade
# has succeeded. A database with personal data needs an encrypted backup instead: see
# migration_checkpoint() and R/maintenance/backup.R.

MIGRATION_COPIES <- "migration-copies"

# Signals an error, which stops the migration, unless a checked copy exists.
copy_before_migration <- function(con) {
  check_integrity(con)
  source <- DBI::dbGetQuery(con, "PRAGMA database_list")
  path <- source$file[source$name == "main"]
  if (!nzchar(path)) {
    return(invisible())
  }

  needed <- 2 * sum(file.size(c(path, paste0(path, "-wal"))), na.rm = TRUE)
  if (free_bytes(dirname(path)) < needed) {
    database_abort("There is not enough free disk space to copy the database before migrating")
  }

  dir <- file.path(dirname(path), MIGRATION_COPIES)
  old_mask <- Sys.umask("077")
  on.exit(Sys.umask(old_mask))
  dir.create(dir, showWarnings = FALSE, mode = "0700")
  stamp <- format(Sys.time(), "%Y%m%dT%H%M%SZ", tz = "UTC")
  # tempfile() never returns an existing name, and VACUUM INTO refuses one.
  copy <- tempfile(paste0("before-", stamp, "-"), dir, ".sqlite")
  verified <- FALSE
  on.exit(if (!verified) unlink(copy), add = TRUE)

  DBI::dbExecute(con, "VACUUM INTO ?", params = list(copy))
  Sys.chmod(copy, "600")
  DBI::dbExecute(con, "ATTACH ? AS migration_copy", params = list(copy))
  tryCatch(
    {
      check_integrity(con, "migration_copy")
      same_rows <- identical(table_row_counts(con, "migration_copy"), table_row_counts(con))
      history <- "SELECT version, name, checksum FROM %s.schema_migrations ORDER BY version"
      same_history <- identical(
        DBI::dbGetQuery(con, sprintf(history, "migration_copy")),
        DBI::dbGetQuery(con, sprintf(history, "main"))
      )
      if (!same_rows || !same_history) {
        database_abort("The copy made before the migration differs from the database")
      }
    },
    finally = DBI::dbExecute(con, "DETACH migration_copy")
  )
  verified <- TRUE
  invisible(copy)
}

# `schema` is a name from this file, never input.
check_integrity <- function(con, schema = "main") {
  problems <- DBI::dbGetQuery(con, sprintf("PRAGMA %s.integrity_check", schema))[[1]]
  if (!identical(problems, "ok")) {
    database_abort("The database fails its integrity check")
  }
  if (nrow(DBI::dbGetQuery(con, sprintf("PRAGMA %s.foreign_key_check", schema))) > 0) {
    database_abort("The database has foreign key violations")
  }
}

table_row_counts <- function(con, schema = "main") {
  tables <- DBI::dbGetQuery(con, sprintf(
    "SELECT name FROM %s.sqlite_schema
     WHERE type = 'table' AND name NOT LIKE 'sqlite\\_%%' ESCAPE '\\' ORDER BY name", schema
  ))$name
  vapply(tables, function(table) {
    name <- DBI::dbQuoteIdentifier(con, DBI::Id(schema, table))
    as.numeric(DBI::dbGetQuery(con, paste("SELECT count(*) FROM", name))[[1]])
  }, numeric(1))
}

# R has no function for this. `df -Pk` has one POSIX format on macOS and Linux.
free_bytes <- function(dir) {
  line <- utils::tail(system2("df", c("-Pk", shQuote(dir)), stdout = TRUE), 1)
  kilobytes <- sub("^.* +([0-9]+) +[0-9]+% .*$", "\\1", line)
  if (!grepl("^[0-9]+$", kilobytes)) {
    database_abort("The free disk space could not be determined")
  }
  as.numeric(kilobytes) * 1024
}
