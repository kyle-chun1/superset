# Synchronization of the local database with Garmin:
#   Rscript garmin_sync.R --help
#
# Reading from Garmin is not approved yet and is refused. See the page about synchronization in
# the documentation of the integrations.

# Library warnings can quote a request address, so none are shown.
options(warn = -1)

source("R/load.R")
load_backend(".")
Sys.umask("077")

result <- run_sync_command(
  commandArgs(trailingOnly = TRUE),
  load = function() {
    if (Sys.getenv("SUPERSET_ENV") != "test") load_env_file("../.env")
    list(
      config = load_config(), backup = load_backup_config(), garmin = load_garmin_config(),
      sync = load_sync_config()
    )
  },
  migrations_dir = "migrations", definitions_dir = "definitions"
)
if (!is.null(result$output)) cat(result$output, "\n", sep = "")
if (!is.null(result$error)) message(result$error)
quit(save = "no", status = result$status)
