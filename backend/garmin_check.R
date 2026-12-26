# Live Garmin check for M1.3. For the owner to run, never CI or an agent:
#   Rscript garmin_check.R --live
#
# It contacts Garmin with the owner's key and prints field names, types and
# counts. It prints no measurement and saves nothing. See docs/integrations/garmin.md.

# Library warnings can quote a request address, so none are shown.
options(warn = -1)

source("R/load.R")
load_backend(".")

main <- function(args) {
  if (!identical(args, "--live")) {
    config_error(
      "This contacts Garmin with your API key. Read docs/integrations/garmin.md, ",
      "then run it again with --live"
    )
  }
  if (Sys.getenv("SUPERSET_ENV") != "test") load_env_file("../.env")
  config <- load_garmin_config()
  if (!is.null(config$problem)) config_error(config$problem)
  report <- garmin_capability_check(garmin_client(config), Sys.Date())
  cat(jsonlite::toJSON(report, auto_unbox = TRUE, pretty = TRUE, na = "null"), "\n")
  if (any(vapply(report, function(r) r$outcome != "ok", logical(1)))) quit(status = 2)
}

tryCatch(
  main(commandArgs(trailingOnly = TRUE)),
  # Unknown errors are not printed, because they could contain response data.
  superset_config_error = function(e) {
    message(conditionMessage(e))
    quit(status = 1)
  },
  garmin_error = function(e) {
    message(conditionMessage(e))
    quit(status = 1)
  },
  error = function(e) {
    message("The check failed unexpectedly. No details are shown, to protect your data.")
    quit(status = 1)
  }
)
