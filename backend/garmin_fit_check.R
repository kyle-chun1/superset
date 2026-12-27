# Inspection of original activity files for M2.4. With --live it is for the owner to run,
# never CI or an agent:
#   Rscript garmin_fit_check.R --help
#
# It prints counts, sizes and field names, but no measurement, and it saves nothing. The
# details are in docs/integrations/garmin-files.md.

# Library warnings can quote a request address, so none are shown.
options(warn = -1)

source("R/load.R")
load_backend(".")

result <- run_file_check(commandArgs(trailingOnly = TRUE), open_client = function(limit) {
  if (Sys.getenv("SUPERSET_ENV") != "test") load_env_file("../.env")
  config <- load_garmin_config()
  if (!is.null(config$problem)) config_error(config$problem)
  garmin_client(config, limit = limit)
})
if (!is.null(result$output)) cat(result$output, "\n", sep = "")
if (!is.null(result$error)) message(result$error)
quit(status = result$status)
