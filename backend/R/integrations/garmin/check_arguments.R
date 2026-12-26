# Command line of the live check. Everything is validated here, before settings, the
# key or the network are touched. Messages are fixed and never repeat an argument,
# because a secret could be pasted by mistake.

# This application's own safety limit for one check, not a limit of Garmin's.
GARMIN_CHECK_MAX_DAYS <- 7L

GARMIN_CHECK_HELP <- "Check Superset's Garmin adapter against your own Garmin account.

Usage, from the backend directory:
  Rscript garmin_check.R --live
  Rscript garmin_check.R --live --from YYYY-MM-DD --to YYYY-MM-DD
  Rscript garmin_check.R --help

Options:
  --live   Required. Allows this run to contact Garmin with your API key.
  --from   First date to check. Must be used together with --to.
  --to     Last date to check. It cannot be in the future.
  --help   Show this text. Must be used alone. Reads no settings and contacts nobody.

Dates are local calendar dates and both ends are included. One run covers at most
7 days. Longer ranges are refused, not split. Without dates, the check covers today
and the 6 days before it, in this computer's time zone.

Example with made-up dates:
  Rscript garmin_check.R --live --from 2024-02-26 --to 2024-03-03

Output is JSON with outcomes, counts, documented field names and types. It contains
no measurement, date, name, identifier or credential, and nothing is saved.

The run stops at the first credential or rate-limit problem. Do not repeat it after
authentication_failed, authorization_denied or rate_limited.

Exit status:
  0  The check finished. Read the report: records can still be absent or invalid.
  1  Refused or failed before a report: arguments, settings or an unexpected error.
  2  A report was printed, and an operation failed or was incomplete."

# Returns "help", or the first and last date to check. `today` is the local date.
parse_check_arguments <- function(args, today) {
  if (identical(args, "--help")) {
    return("help")
  }
  refuse <- function(problem) config_error(problem, " Run it with --help for usage.")
  given <- list()
  i <- 1L
  while (i <= length(args)) {
    flag <- args[i]
    if (!flag %in% c("--live", "--from", "--to")) {
      refuse("An argument is not supported here.")
    }
    if (!is.null(given[[flag]])) refuse("An option was given more than once.")
    if (flag == "--live") {
      given[[flag]] <- TRUE
    } else {
      i <- i + 1L
      if (i > length(args) || startsWith(args[i], "--")) {
        refuse("--from and --to each need a date.")
      }
      given[[flag]] <- args[i]
    }
    i <- i + 1L
  }

  if (is.null(given[["--live"]])) {
    refuse("This contacts Garmin with your API key, so it needs --live.")
  }
  from <- given[["--from"]]
  to <- given[["--to"]]
  if (is.null(from) && is.null(to)) {
    return(list(from = today - (GARMIN_CHECK_MAX_DAYS - 1L), to = today))
  }
  if (is.null(from) || is.null(to)) refuse("--from and --to must be used together.")

  from <- garmin_date(from)
  to <- garmin_date(to)
  if (is.na(from) || is.na(to)) refuse("Dates must be real dates written as YYYY-MM-DD.")
  if (from > to) refuse("--from must not be later than --to.")
  if (to > today) refuse("--to must not be in the future.")
  if (as.integer(to - from) + 1L > GARMIN_CHECK_MAX_DAYS) {
    refuse("One check covers at most 7 days, counting both ends.")
  }
  list(from = from, to = to)
}
