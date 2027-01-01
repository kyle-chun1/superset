# Every number that limits a synchronization. The defaults are the owner's decisions for the first
# live use (M2.6), half of what was approved for M2.5. Raising one needs evidence and the owner.
# They are Superset's own ceilings and not limits that Garmin has published. A setting can make a
# synchronization more careful than the default and never less: that needs a change here.

# default, smallest and largest allowed value. All are whole numbers.
SYNC_LIMITS <- list(
  # Physical attempts. Files and tokens are included in the total, so one alone could never read.
  run_requests = c(50, 2, 50), hour_requests = c(75, 2, 75), day_requests = c(250, 2, 250),
  run_files = c(10, 0, 10), hour_files = c(15, 0, 15), day_files = c(50, 0, 50),
  run_tokens = c(2, 1, 2), hour_tokens = c(4, 1, 4), day_tokens = c(8, 1, 8),
  # Seconds between two attempts.
  json_interval = c(1, 1, 3600), file_interval = c(3, 3, 3600), token_interval = c(10, 10, 3600),
  # Attempts for one read, and the waits between them.
  json_attempts = c(3, 1, 3), file_attempts = c(2, 1, 2),
  first_backoff = c(2, 2, 60), longest_backoff = c(60, 2, 60),
  rate_limit_cooldown = c(900, 900, 86400),
  # Deadlines in seconds.
  json_timeout = c(30, 5, 30), token_timeout = c(30, 5, 30), file_timeout = c(120, 5, 120),
  decoder_timeout = c(60, 5, 60),
  incremental_seconds = c(600, 300, 600), backfill_seconds = c(1800, 300, 1800),
  shutdown_seconds = c(30, 30, 120),
  # Ownership. The lease outlasts every single operation.
  heartbeat_seconds = c(10, 1, 10), lease_seconds = c(180, 180, 3600),
  # How many days are read again, today included. Never more than fit into one request.
  lookback_activity_list = c(14, 1, 90), lookback_daily_summary = c(7, 1, 90),
  lookback_sleep_daily = c(7, 1, 31), lookback_hrv_daily = c(7, 1, 28),
  lookback_weight = c(14, 1, 90),
  # After how many days history is read again. Targets, not promises.
  reconcile_activity_list = c(30, 7, 3650), reconcile_daily_summary = c(30, 7, 3650),
  reconcile_sleep_daily = c(30, 7, 3650), reconcile_hrv_daily = c(30, 7, 3650),
  reconcile_weight = c(30, 7, 3650), reconcile_activity_detail = c(90, 7, 3650),
  reconcile_original_file = c(180, 7, 3650),
  absence_checks = c(3, 3, 100),
  # Attempts for one item over several executions, and the first wait. Each next wait is four
  # times as long, up to a day.
  recovery_attempts = c(5, 1, 5), recovery_wait = c(900, 900, 86400)
)

# Shares of the data requests, during and after the backfill of history.
SYNC_SHARES <- list(
  during = c(incremental = 70, reconciliation = 10, backfill = 20),
  after = c(incremental = 70, reconciliation = 30)
)
SYNC_LOG_DAYS <- 30

# `given` holds the settings that differ, by name, and optionally history_start, the earliest day
# to look at, and excluded_domains. Without the first no history is read. Stops with a message that
# never repeats a value.
sync_settings <- function(given = list()) {
  settings <- lapply(SYNC_LIMITS, `[[`, 1)
  if (!is.list(given) || (length(given) > 0 && is.null(names(given))) ||
        anyDuplicated(names(given))) {
    config_error("The synchronization settings must be one object with a name for each setting")
  }
  others <- c("history_start", "excluded_domains")
  unknown <- setdiff(names(given), c(names(SYNC_LIMITS), others))
  if (length(unknown) > 0) {
    config_error("The synchronization settings contain a name that does not exist")
  }
  for (name in setdiff(names(given), others)) {
    value <- given[[name]]
    range <- SYNC_LIMITS[[name]][2:3]
    if (!is_count(value) || value < range[1] || value > range[2]) {
      config_error(sprintf(
        "The setting %s must be a whole number from %.0f to %.0f", name, range[1], range[2]
      ))
    }
    settings[[name]] <- value
  }
  for (kind in c("requests", "files", "tokens")) {
    limits <- unlist(settings[paste0(c("run_", "hour_", "day_"), kind)])
    if (is.unsorted(limits)) {
      config_error(
        "The limit of ", kind, " for a day must not be below the one for an hour or a run"
      )
    }
  }
  # Else the first file would end every execution before anything is read.
  needed <- settings$token_timeout + settings$token_interval + settings$file_timeout +
    settings$decoder_timeout
  if (min(settings$incremental_seconds, settings$backfill_seconds) - settings$shutdown_seconds <
        needed) {
    config_error("The time for an execution is too short for a token and one file")
  }
  if (settings$first_backoff > settings$longest_backoff) {
    config_error("The setting first_backoff must not be above longest_backoff")
  }
  if (!is.null(given$history_start)) {
    if (!is_calendar_date(given$history_start) || given$history_start < "1990-01-01") {
      config_error("The setting history_start must be a real date from 1990 on, as YYYY-MM-DD")
    }
    settings$history_start <- given$history_start
  }
  excluded <- unlist(given$excluded_domains)
  if (!is.null(given$excluded_domains) &&
        (!is.character(excluded) || anyDuplicated(excluded) ||
           !all(excluded %in% names(SYNC_DOMAINS)) ||
           length(excluded) == length(SYNC_DOMAINS))) {
    config_error("The setting excluded_domains must be a list of some kinds of data")
  }
  settings$excluded_domains <- excluded
  settings
}

# The settings file, checked. It is optional: NULL gives the defaults.
read_sync_settings <- function(path) {
  if (is.null(path)) {
    return(sync_settings())
  }
  given <- tryCatch(
    jsonlite::parse_json(paste(readLines(path, warn = FALSE), collapse = "\n")),
    error = function(e) NULL, warning = function(w) NULL
  )
  if (is.null(given)) config_error("The file of SUPERSET_SYNC_SETTINGS_FILE is not readable JSON")
  sync_settings(given)
}
