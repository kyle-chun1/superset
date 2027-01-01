# Create or upgrade a database file and tie it to one environment.
#
# The environment is recorded in the file itself. A test or development process
# pointed at a production file is refused before any schema change.
initialize_database <- function(config, migrations_dir, backup = NULL, source_root = "..") {
  # A new database must not take the place of one that was lost in the middle of something.
  if (!file.exists(config$db_path) && file.exists(restore_folder(config$db_path))) {
    database_abort("A restoration was prepared and the database is missing")
  }
  with_database(config$db_path, create = TRUE, function(con) {
    assert_environment(con, config$environment)
    applied <- migrate_database(
      con, migrations_dir, migration_checkpoint(config, backup, source_root)
    )
    set_metadata_once(con, "environment", config$environment)
    applied
  })
}

# Real data is never copied in plain text, and never migrated without a verified encrypted backup.
# The only exception is a test database, which can only lie in the temporary folder.
migration_checkpoint <- function(config, backup, source_root) {
  function(con) {
    if (config$environment == "test" || !holds_personal_data(con)) {
      return(copy_before_migration(con))
    }
    if (is.null(backup)) backup <- list(dir = NULL, recipients = character(), problem = NULL)
    release <- take_process_lock(paste0(config$db_path, ".sync-lock"))
    if (is.null(release)) maintenance_abort("busy")
    on.exit(release())
    create_backup(con, config, backup, source_root, kind = "migration")
    NULL
  }
}

assert_environment <- function(con, environment) {
  recorded <- get_metadata(con, "environment")
  if (!is.na(recorded) && recorded != environment) {
    database_abort(
      "Database belongs to the '", recorded, "' environment, not '", environment, "'"
    )
  }
}

get_metadata <- function(con, key) {
  if (!DBI::dbExistsTable(con, "app_metadata")) {
    return(NA_character_)
  }
  value <- DBI::dbGetQuery(
    con, "SELECT value FROM app_metadata WHERE key = ?",
    params = list(key)
  )$value
  if (length(value) == 0) NA_character_ else value
}

set_metadata_once <- function(con, key, value) {
  DBI::dbExecute(
    con,
    "INSERT INTO app_metadata (key, value) VALUES (?, ?)
     ON CONFLICT (key) DO NOTHING",
    params = list(key, value)
  )
}
