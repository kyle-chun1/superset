# Command line of the original-file check. As in the other check, everything is validated
# before settings, the key or the network are touched, and messages never repeat an
# argument or a line of the list.

# What one run may request. The owner authorized three activities first and now one more, so
# the command allows one download and one token. Only tests pass other limits.
FILE_CHECK_REQUESTS <- c(files = 1L, token_exchanges = 1L)
FILE_CHECK_LIST_MAX_BYTES <- 1024

FILE_CHECK_HELP <- "Inspect the original file of one of your own Garmin activities.

Usage, from the backend directory:
  Rscript garmin_fit_check.R
  Rscript garmin_fit_check.R --activities FILE
  Rscript garmin_fit_check.R --live --activities FILE
  Rscript garmin_fit_check.R --help

Without --live, this only checks your computer: the decoder, the temporary folder and,
if given, the list. It reads no settings and contacts nobody. It also removes what an
interrupted run may have left behind.

Options:
  --live        Contact Garmin with your API key and download the listed activity.
  --activities  A private text file with 1 activity identifier. Only you may have access
                to it (chmod 600), and it must be outside the repository. Empty lines
                and lines that start with # are ignored.
  --help        Show this text. Must be used alone.

Limits of one live run: 1 download and 1 token request, neither ever repeated. 10 minutes in
total, 50 MiB downloaded, 200 MiB unpacked and 32 files in the archive. The
decoder may use 512 MiB of memory.

Output is JSON with counts, sizes, known field names and units. It contains no
measurement, date, place, name, identifier or credential. Each original file is deleted
as soon as it has been read, and nothing is saved.

The run stops at the first credential, permission or rate-limit problem. Do not repeat a
live run without agreeing on it first: every run downloads again.

Exit status:
  0  The check finished without a problem.
  1  Refused or failed before a report: arguments, settings or an unexpected error.
  2  A report was printed, and something in it needs attention."

# Returns "help" or list(live, list_file).
parse_file_check_arguments <- function(args) {
  if (identical(args, "--help")) {
    return("help")
  }
  refuse <- function(problem) config_error(problem, " Run it with --help for usage.")
  live <- FALSE
  path <- NULL
  i <- 1L
  while (i <= length(args)) {
    if (args[i] == "--live" && !live) {
      live <- TRUE
    } else if (args[i] == "--activities" && is.null(path)) {
      i <- i + 1L
      if (i > length(args) || startsWith(args[i], "--") || !nzchar(args[i])) {
        refuse("--activities needs a file.")
      }
      path <- args[i]
    } else {
      refuse("An argument is not supported here, or was given more than once.")
    }
    i <- i + 1L
  }
  if (live && is.null(path)) refuse("--live needs --activities.")
  list(live = live, list_file = path)
}

# The identifiers stay text from here to the request.
read_activity_list <- function(path, source_root = "..", most = FILE_CHECK_REQUESTS[["files"]]) {
  problem <- private_file_problem(path.expand(path), source_root, FILE_CHECK_LIST_MAX_BYTES)
  if (identical(problem, "missing")) config_error("The list of activities was not found.")
  if (!is.null(problem)) {
    config_error(
      "The list of activities is unsafe or unusable. It must be a small file outside the ",
      "repository that only you can access (chmod 600)."
    )
  }
  ids <- trimws(readLines(path, warn = FALSE, skipNul = TRUE))
  ids <- ids[nzchar(ids) & !startsWith(ids, "#")]
  if (!all(vapply(ids, is_file_id, logical(1)))) {
    config_error("The list has a line that is not an activity identifier.")
  }
  if (length(ids) == 0) config_error("The list has no activity identifier.")
  if (anyDuplicated(ids) > 0) config_error("The list names an activity twice.")
  if (length(ids) > most) {
    config_error("The list has more activities than this check may download.")
  }
  ids
}
