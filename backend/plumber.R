# Backend entry point. Run from the backend directory so renv activates:
#   Rscript plumber.R            start the API
#   Rscript plumber.R --init-db  create or upgrade the database, then exit
#   Rscript plumber.R --open     sign in to the running application with the default browser

source("R/load.R")
load_backend(".")

main <- function(args) {
  if (length(args) > 1 || !all(args %in% c("--init-db", "--open"))) {
    config_error("Unknown argument. The options are --init-db and --open")
  }
  # New files hold personal health data: readable by the owner only.
  Sys.umask("077")
  if (Sys.getenv("SUPERSET_ENV") != "test") {
    load_env_file("../.env")
  }
  config <- load_config()

  if ("--open" %in% args) {
    return(invisible(open_sign_in(config$db_path)))
  }

  init_only <- "--init-db" %in% args
  # Production upgrades must be a deliberate step taken after a backup.
  if (init_only || config$environment != "production") {
    applied <- initialize_database(config, "migrations", load_backup_config())
    log_event("info", "database_ready", migrations_applied = length(applied))
  }
  if (init_only) {
    return(invisible())
  }

  garmin <- load_garmin_config()
  if (!is.null(garmin$problem)) {
    log_event("warn", "garmin_config_invalid", reason = garmin$problem)
  }

  sync <- load_sync_config()
  if (!is.null(sync$problem)) {
    log_event("warn", "sync_config_invalid", reason = sync$problem)
  }

  overdue <- overdue_work(config$db_path)
  if (length(overdue) > 0) {
    log_event("warn", "owner_attention", reason = paste(overdue, collapse = ","))
  }

  migrations_dir <- normalizePath("migrations")
  source_root <- normalizePath("..")
  access <- new_access()
  api <- build_api(
    function() database_is_healthy(config, migrations_dir),
    function() garmin_status(garmin, source_root),
    function() with_database(config$db_path, function(con) sync_status(con, sync)),
    allowed_hosts(c(config$port, config$frontend_port)), access
  )
  api <- plumber::pr_hook(api, "exit", function() log_event("info", "server_stopped"))
  log_event(
    "info", "server_starting",
    environment = config$environment, host = config$host, port = config$port
  )
  on.exit(remove_sign_in(config$db_path, access))
  write_sign_in(config$db_path, access, config)
  plumber::pr_run(api, host = config$host, port = config$port, quiet = TRUE)
}

tryCatch(
  main(commandArgs(trailingOnly = TRUE)),
  interrupt = function(i) invisible(),
  error = function(e) {
    log_event("error", "startup_failed", reason = safe_reason(e))
    quit(status = 1)
  }
)
