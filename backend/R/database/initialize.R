# Create or upgrade a database file and tie it to one environment.
#
# The environment is recorded in the file itself. A test or development process
# pointed at a production file is refused before any schema change.
initialize_database <- function(config, migrations_dir) {
  with_database(config$db_path, create = TRUE, function(con) {
    assert_environment(con, config$environment)
    applied <- migrate_database(con, migrations_dir)
    set_metadata_once(con, "environment", config$environment)
    applied
  })
}

assert_environment <- function(con, environment) {
  recorded <- get_metadata(con, "environment")
  if (!is.na(recorded) && recorded != environment) {
    stop(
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
