# Live Garmin check for M1.3. For the owner to run, never CI or an agent:
#   Rscript garmin_check.R --help
#
# It contacts Garmin with the owner's key and prints field names, types and counts.
# It prints no measurement and saves nothing. See docs/integrations/garmin.md.

# Library warnings can quote a request address, so none are shown.
options(warn = -1)

source("R/load.R")
load_backend(".")

result <- run_garmin_check(commandArgs(trailingOnly = TRUE), open_client = function() {
  if (Sys.getenv("SUPERSET_ENV") != "test") load_env_file("../.env")
  config <- load_garmin_config()
  if (!is.null(config$problem)) config_error(config$problem)
  garmin_client(config)
})
if (!is.null(result$output)) cat(result$output, "\n", sep = "")
if (!is.null(result$error)) message(result$error)
quit(status = result$status)
