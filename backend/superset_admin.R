# Backup, restoration, deletion, redaction, checks and the stages of the first live use:
#   Rscript superset_admin.R help
#
# Only for the owner, on the computer itself. Nothing here is reachable through the API.

# Library warnings can quote data, so none are shown.
options(warn = -1)

source("R/load.R")
load_backend(".")
Sys.umask("077")

result <- run_admin_command(
  commandArgs(trailingOnly = TRUE),
  load = function() {
    if (Sys.getenv("SUPERSET_ENV") != "test") load_env_file("../.env")
    list(
      config = load_config(), backup = load_backup_config(), garmin = load_garmin_config(),
      sync = load_sync_config(), source_root = ".."
    )
  }
)
if (!is.null(result$output)) cat(result$output, "\n", sep = "")
if (!is.null(result$error)) message(result$error)
quit(save = "no", status = result$status)
