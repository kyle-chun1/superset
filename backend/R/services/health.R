# TRUE only when the database can be opened, belongs to this environment, and
# has exactly the schema this code expects.
database_is_healthy <- function(config, migrations_dir) {
  tryCatch(
    with_database(config$db_path, function(con) {
      pending <- pending_migrations(con, read_migrations(migrations_dir))
      if (nrow(pending) > 0) {
        database_abort("Database has pending migrations")
      }
      assert_environment(con, config$environment)
      TRUE
    }),
    error = function(e) {
      log_event("error", "database_unhealthy", reason = safe_reason(e))
      FALSE
    }
  )
}
