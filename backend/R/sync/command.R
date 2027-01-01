# The command line of synchronization, for the owner now and for a scheduler later. Everything
# is checked before the database, the key or the network are touched, and messages never repeat
# an argument or a line of a list.

# The owner has not yet approved a synchronization with the real provider. That is part of
# M2.6. Until then the command refuses, whatever the settings say.
LIVE_SYNC_AUTHORIZED <- FALSE

SYNC_LIST_MAX_BYTES <- 1024

SYNC_HELP <- "Synchronize the local database with Garmin.

Usage, from the backend directory:
  Rscript garmin_sync.R --status
  Rscript garmin_sync.R --revalidate [--retry]
  Rscript garmin_sync.R --cancel
  Rscript garmin_sync.R --live [--incremental | --backfill | --reconcile]
                        [--only NAMES] [--activities FILE] [--retry] [--if-due]
  Rscript garmin_sync.R --stage NAME [--retry]      (--retry: not with G1)
  Rscript garmin_sync.R --help

Reading from Garmin is not approved yet, so --live is refused in this version, and so is every
stage that the code does not permit.

Options:
  --status       Print what has been read, what is waiting and what needs attention.
  --revalidate   Interpret what is stored again with the present rules. Contacts nobody.
  --cancel       Ask a running synchronization to stop. What it has saved stays.
  --live         Read from Garmin: recent days, a part of the history and a part of what was
                 read long ago. One of the next three options limits it to one of these.
  --incremental  Only recent days.
  --backfill     Only history, for up to 30 minutes instead of 10.
  --reconcile    Only what was read long ago.
  --only         Kinds of data, separated by commas: activities, recordings, daily, sleep,
                 hrv, body.
  --activities   Only the activities listed in a private text file, one identifier in a line.
                 Only you may have access to it (chmod 600), outside the repository.
  --retry        Also take up what has failed before. This changes no limit.
  --if-due       Do nothing if the last execution for everything began less than six hours ago,
                 complete or not. For a later scheduler. Executions that were missed are not
                 made up for one by one.
  --stage        Run one stage of the first live use, G1 to G6. The owner has to authorize it
                 first with superset_admin.R, and that alone decides what is read.

Limits on requests, waits and times apply to every form of this command and across runs.

Exit status:
  0  Done.
  1  Refused, or it failed. What was saved before stays.
  2  Stopped early in an orderly way, for example at a limit. Run it again later."

# Returns list(action, request), or list(action = "help").
parse_sync_arguments <- function(args) {
  refuse <- function(problem) config_error(problem, " Run it with --help for usage.")
  single <- c(`--help` = "help", `--status` = "status", `--cancel` = "cancel")
  if (length(args) == 1 && args %in% names(single)) {
    return(list(action = single[[args]]))
  }
  modes <- c(
    `--incremental` = "incremental", `--backfill` = "backfill", `--reconcile` = "reconciliation"
  )
  flags <- c("--live", "--revalidate", "--retry", "--if-due", names(modes))
  given <- character()
  values <- list()
  while (length(args) > 0) {
    option <- args[1]
    args <- args[-1]
    if (option %in% c(given, names(values)) ||
          !option %in% c(flags, "--only", "--activities", "--stage")) {
      refuse("An argument is not supported here, or was given more than once.")
    }
    if (option %in% flags) {
      given <- c(given, option)
    } else {
      if (length(args) == 0 || !nzchar(args[1]) || startsWith(args[1], "--")) {
        refuse(paste(option, "needs a value."))
      }
      values[[option]] <- args[1]
      args <- args[-1]
    }
  }
  if (!is.null(values[["--stage"]])) {
    if (length(values) > 1 || length(setdiff(given, "--retry")) > 0 ||
          !values[["--stage"]] %in% names(STAGE_LIMITS)) {
      refuse("--stage needs one of G1 to G6, and only --retry can be added.")
    }
    # The first stage only exchanges the key. There is nothing that it could take up again.
    if (values[["--stage"]] == "G1" && "--retry" %in% given) {
      refuse("--retry is not possible with the stage G1.")
    }
    return(list(action = "run", request = list(
      mode = if (values[["--stage"]] == "G1") "incremental" else "backfill",
      stage = values[["--stage"]], retry = "--retry" %in% given
    )))
  }
  if (sum(c("--live", "--revalidate") %in% given) != 1) {
    refuse("Say what to do: --status, --revalidate, --cancel, --live or --stage.")
  }
  mode <- modes[intersect(names(modes), given)]
  if (length(mode) > 1) refuse("Only one of --incremental, --backfill and --reconcile is possible.")
  live <- "--live" %in% given
  if (!live && (length(mode) > 0 || length(values) > 0 || "--if-due" %in% given)) {
    refuse("--revalidate always covers everything that is stored.")
  }
  if (length(mode) > 0 && !is.null(values[["--activities"]])) {
    refuse("--activities reads single activities, so it has no other mode.")
  }
  domains <- if (!is.null(values[["--only"]])) strsplit(values[["--only"]], ",", fixed = TRUE)[[1]]
  if (!is.null(domains) && (length(domains) == 0 || anyDuplicated(domains) ||
                              !all(domains %in% names(SYNC_DOMAINS)))) {
    refuse("--only has a name that does not exist.")
  }
  if (!is.null(domains) && !is.null(values[["--activities"]]) &&
        !all(domains %in% c("activities", "recordings"))) {
    refuse("--activities can only be combined with --only activities or --only recordings.")
  }
  mode <- if (!live) {
    "local"
  } else if (!is.null(values[["--activities"]])) {
    "incremental"
  } else {
    c(unname(mode), "full")[1]
  }
  list(action = "run", request = list(
    mode = mode, domains = domains, list_file = values[["--activities"]],
    retry = "--retry" %in% given, if_due = "--if-due" %in% given
  ))
}

# Four complete executions a day. A few minutes are allowed for a scheduler that is not exact.
# Only the last one counts, so after a pause there is one execution and not one for each missed.
SYNC_INTERVAL_SECONDS <- 6 * 3600 - 300
sync_is_due <- function(con, now = as.numeric(Sys.time())) {
  last <- db_query(
    con, "SELECT max(started_at) AS at FROM sync_runs 
          WHERE mode = 'full' AND selection = 0 AND state <> 'running'"
  )$at
  # A time in the future comes from a clock that was wrong.
  is.na(last) || !between(now - seconds_of(last), 0, SYNC_INTERVAL_SECONDS)
}
between <- function(x, low, high) x >= low && x < high

# Run the command. `load()` reads the settings and returns list(config, backup, garmin, sync), and
# `send` replaces the network in tests. Returns the exit status and the text to print.
run_sync_command <- function(args, load, migrations_dir, definitions_dir, source_root = "..",
                             live_authorized = LIVE_SYNC_AUTHORIZED,
                             live_stages = LIVE_STAGES_PERMITTED, send = NULL, ...) {
  failed <- function(text) list(status = 1L, output = NULL, error = text)
  tryCatch(
    {
      command <- parse_sync_arguments(args)
      if (command$action == "help") {
        return(list(status = 0L, output = SYNC_HELP, error = NULL))
      }
      request <- command$request
      permitted <- if (is.null(request$stage)) live_authorized else request$stage %in% live_stages
      if (command$action == "run" && request$mode != "local" && !permitted) {
        config_error("Reading from Garmin is not approved yet. Nothing was requested.")
      }
      settings <- load()
      if (!is.null(settings$sync$problem)) config_error(settings$sync$problem)
      if (!database_is_healthy(settings$config, migrations_dir)) {
        config_error("The database is not ready. Run: make db-init")
      }
      path <- settings$config$db_path
      if (command$action == "cancel") {
        return(cancel_synchronization(path))
      }
      if (isTRUE(request$if_due) && !with_database(path, sync_is_due)) {
        return(list(status = 0L, error = NULL, output = "No synchronization is due."))
      }
      excluded <- settings$sync$settings$excluded_domains
      if (!is.null(request$domains) && any(request$domains %in% excluded)) {
        config_error("One of these kinds of data is excluded in the settings.")
      }
      result <- if (command$action == "run") {
        if (!is.null(request$list_file)) {
          request$activities <- read_activity_list(
            request$list_file, source_root, settings$sync$settings$run_files
          )
        }
        synchronize(
          path, definitions_dir, settings$sync$settings, request,
          open_client = sync_client(settings$garmin, source_root, send),
          source_root = source_root,
          use = c(settings[setdiff(names(settings), "source_root")],
                  list(source_root = source_root)), ...
        )
      }
      status <- with_database(path, function(con) sync_status(con, settings$sync))
      report <- c(if (!is.null(result)) list(execution = result), list(status = status))
      list(
        status = exit_status(result), error = NULL,
        output = as.character(jsonlite::toJSON(
          report, auto_unbox = TRUE, pretty = TRUE, null = "null", na = "null"
        ))
      )
    },
    superset_config_error = function(e) failed(conditionMessage(e)),
    garmin_error = function(e) failed(conditionMessage(e)),
    ingest_error = function(e) failed(conditionMessage(e)),
    interrupt = function(e) failed("The command was interrupted. What was saved stays."),
    # Unknown errors are not shown, because they could contain data.
    error = function(e) {
      failed("The command failed unexpectedly. No details are shown, to protect your data.")
    }
  )
}

# An execution that finished although something important was not read has a reason.
exit_status <- function(result) {
  if (is.null(result) || result$state == "finished" && is.na(result$reason)) {
    0L
  } else if (result$state %in% c("suspended", "cancelled")) {
    2L
  } else {
    1L
  }
}

# The one client that exists, with the gate around its network function.
sync_client <- function(garmin, source_root, send = NULL) {
  function(limit, clock) {
    if (!is.null(garmin$problem)) garmin_abort("configuration_invalid")
    garmin_client(
      garmin, source_root, send = send, limit = limit,
      clock = function() as.POSIXct(clock$now(), origin = "1970-01-01")
    )
  }
}

# A request to stop is seen before the next request and at each heartbeat of a wait.
cancel_synchronization <- function(path) {
  asked <- with_database(path, function(con) {
    ingest_transaction(con, function() {
      db_execute(
        con, "UPDATE sync_runs SET cancel_requested = 1 WHERE state = 'running'"
      )
    })
  })
  list(
    status = 0L, error = NULL,
    output = if (asked > 0) {
      "The synchronization will stop soon."
    } else {
      "No synchronization is running."
    }
  )
}
