# Centralized runtime configuration.
#
# Every setting comes from a SUPERSET_* environment variable and is validated
# once, here. The rest of the backend receives the resulting list and never
# reads the environment itself.

ENVIRONMENTS <- c("development", "test", "production")

# The local key does not replace a login, and in production it will sit behind a
# reverse proxy on the same machine, so only loopback addresses are accepted.
LOOPBACK_HOSTS <- c("127.0.0.1", "::1")

config_error <- function(...) {
  stop(structure(
    class = c("superset_config_error", "error", "condition"),
    list(message = paste0(...), call = NULL)
  ))
}

# Load KEY=VALUE lines from a local .env file. Variables that are already set
# win, so a command-line override always works.
load_env_file <- function(path) {
  if (!file.exists(path)) {
    return(invisible(FALSE))
  }
  lines <- trimws(readLines(path, warn = FALSE))
  lines <- lines[nzchar(lines) & !startsWith(lines, "#")]
  for (line in lines) {
    if (!grepl("^SUPERSET_[A-Z_]+=", line)) {
      config_error(".env lines must look like SUPERSET_NAME=value")
    }
    key <- sub("=.*$", "", line)
    if (is.na(Sys.getenv(key, unset = NA))) {
      value <- gsub("^([\"'])(.*)\\1$", "\\2", sub("^[^=]*=", "", line))
      do.call(Sys.setenv, stats::setNames(list(value), key))
    }
  }
  invisible(TRUE)
}

load_config <- function(env = Sys.getenv()) {
  read <- function(key, default = "") {
    value <- if (key %in% names(env)) trimws(env[[key]]) else ""
    if (nzchar(value)) value else default
  }

  environment <- read("SUPERSET_ENV", "development")
  if (!environment %in% ENVIRONMENTS) {
    config_error(
      "SUPERSET_ENV must be one of: ", paste(ENVIRONMENTS, collapse = ", ")
    )
  }

  host <- read("SUPERSET_HOST", "127.0.0.1")
  if (!host %in% LOOPBACK_HOSTS) {
    config_error(
      "SUPERSET_HOST must be a loopback address: ",
      paste(LOOPBACK_HOSTS, collapse = " or ")
    )
  }

  list(
    environment = environment,
    host = host,
    port = parse_port(read("SUPERSET_PORT", "8000")),
    # Only to recognize requests that come from Superset's own pages.
    frontend_port = parse_port(read("SUPERSET_FRONTEND_PORT", "5173"), "SUPERSET_FRONTEND_PORT"),
    db_path = resolve_db_path(read("SUPERSET_DB_PATH"), environment)
  )
}

parse_port <- function(value, name = "SUPERSET_PORT") {
  port <- if (grepl("^[0-9]{1,5}$", value)) as.integer(value) else NA_integer_
  if (is.na(port) || port < 1024L || port > 65535L) {
    config_error(name, " must be a whole number from 1024 to 65535")
  }
  port
}

# Development has a default outside the source tree. Test and production must
# be explicit, and a test database must live under the system temporary
# directory so a test run can never open real data by mistake.
resolve_db_path <- function(value, environment) {
  if (!nzchar(value)) {
    if (environment != "development") {
      config_error("SUPERSET_DB_PATH is required when SUPERSET_ENV=", environment)
    }
    value <- file.path(
      tools::R_user_dir("superset", "data"), "development", "superset.sqlite"
    )
  }
  value <- path.expand(value)
  if (!startsWith(value, "/")) {
    config_error("SUPERSET_DB_PATH must be an absolute path")
  }
  if (dir.exists(value)) {
    config_error("SUPERSET_DB_PATH must name a file, not a directory")
  }
  path <- canonical_path(value)
  if (environment == "test" && !is_temporary_path(path)) {
    config_error(
      "SUPERSET_DB_PATH must be under the system temporary directory ",
      "when SUPERSET_ENV=test"
    )
  }
  path
}

# Resolve symlinks and ".." even when the file, or some of its parent
# directories, do not exist yet.
canonical_path <- function(path) {
  if (file.exists(path) || dirname(path) == path) {
    return(normalizePath(path, mustWork = TRUE))
  }
  if (basename(path) %in% c(".", "..")) {
    config_error("SUPERSET_DB_PATH must not contain unresolved '..' segments")
  }
  file.path(sub("/$", "", canonical_path(dirname(path))), basename(path))
}

is_temporary_path <- function(path) {
  root <- normalizePath(dirname(tempdir()), mustWork = TRUE)
  startsWith(path, paste0(root, "/"))
}

GARMIN_TIMEOUT_RANGE_SECONDS <- c(5L, 120L)

# Garmin settings are optional, so a mistake here must not stop the rest of the
# application. Instead of failing, the result carries a `problem`, and the
# integration refuses to run while there is one. Messages name the setting and
# never repeat its value. There is deliberately no setting for Garmin's address:
# credentials can go to one fixed host only.
load_garmin_config <- function(env = Sys.getenv()) {
  read <- function(key) if (key %in% names(env)) trimws(env[[key]]) else ""
  config <- list(
    environment = if (nzchar(read("SUPERSET_ENV"))) read("SUPERSET_ENV") else "development",
    enabled = FALSE, key_file = NULL, timeout_seconds = 30L, problem = NULL
  )

  enabled <- read("SUPERSET_GARMIN_ENABLED")
  if (!enabled %in% c("", "true", "false")) {
    config$problem <- "SUPERSET_GARMIN_ENABLED must be true or false"
    return(config)
  }
  config$enabled <- enabled == "true"

  timeout <- read("SUPERSET_GARMIN_TIMEOUT_SECONDS")
  if (nzchar(timeout)) {
    seconds <- if (grepl("^[0-9]{1,3}$", timeout)) as.integer(timeout) else NA_integer_
    range <- GARMIN_TIMEOUT_RANGE_SECONDS
    if (is.na(seconds) || seconds < range[1] || seconds > range[2]) {
      config$problem <- paste(
        "SUPERSET_GARMIN_TIMEOUT_SECONDS must be a whole number from", range[1], "to", range[2]
      )
      return(config)
    }
    config$timeout_seconds <- seconds
  }

  key_file <- read("SUPERSET_GARMIN_API_KEY_FILE")
  if (nzchar(key_file)) {
    key_file <- path.expand(key_file)
    if (!startsWith(key_file, "/")) {
      config$problem <- "SUPERSET_GARMIN_API_KEY_FILE must be an absolute path"
      return(config)
    }
    config$key_file <- key_file
  }
  config
}

# The optional file with settings for synchronization, checked in R/sync/settings.R. As for
# Garmin, a mistake must not stop the rest of the application, so it becomes a `problem`.
load_sync_config <- function(env = Sys.getenv()) {
  key <- "SUPERSET_SYNC_SETTINGS_FILE"
  path <- if (key %in% names(env)) path.expand(trimws(env[[key]])) else ""
  if (nzchar(path) && !startsWith(path, "/")) {
    return(list(settings = sync_settings(), problem = paste(key, "must be an absolute path")))
  }
  tryCatch(
    list(settings = read_sync_settings(if (nzchar(path)) path), problem = NULL),
    superset_config_error = function(e) {
      list(settings = sync_settings(), problem = conditionMessage(e))
    }
  )
}

# Where encrypted backups go, and the file with the two public keys they are made for. Neither is
# needed to run the application. There is no setting for a private identity, on purpose. As for
# Garmin, a mistake becomes a `problem`, and every command that needs a backup refuses.
load_backup_config <- function(env = Sys.getenv(), source_root = "..") {
  read <- function(key) if (key %in% names(env)) path.expand(trimws(env[[key]])) else ""
  config <- list(dir = NULL, recipients = character(), problem = NULL)
  dir <- read("SUPERSET_BACKUP_DIR")
  file <- read("SUPERSET_BACKUP_RECIPIENTS_FILE")
  if (any(nzchar(c(dir, file)) & !startsWith(c(dir, file), "/"))) {
    config$problem <- paste(
      "SUPERSET_BACKUP_DIR and SUPERSET_BACKUP_RECIPIENTS_FILE must be absolute paths"
    )
    return(config)
  }
  if (nzchar(dir)) config$dir <- dir
  if (nzchar(file)) {
    lines <- read_settled_file(file, source_root)
    if (is.null(lines)) {
      config$problem <- paste(
        "SUPERSET_BACKUP_RECIPIENTS_FILE must be a file that only you can read and change",
        "(chmod 600), outside of this repository, with a direct path through folders that nobody",
        "else can change"
      )
      return(config)
    }
    keys <- lines[nzchar(lines) & !startsWith(lines, "#")]
    if (any(grepl("SECRET", lines, ignore.case = TRUE))) {
      config$problem <- paste(
        "SUPERSET_BACKUP_RECIPIENTS_FILE holds a private identity. It must hold only public keys.",
        "Create new identities, because this one was readable here"
      )
    } else if (length(keys) != 2 || keys[1] == keys[2] || !all(is_age_recipient(keys)) ||
                 length(unique(nchar(keys) > 100)) != 1) {
      config$problem <- paste(
        "SUPERSET_BACKUP_RECIPIENTS_FILE must hold two different public keys of the same kind,",
        "one in a line"
      )
    } else {
      config$recipients <- keys
    }
  }
  config
}

# The lines of a small file that only the owner can use, or NULL. The file must be the same one
# before and after it was read.
read_settled_file <- function(file, source_root, max_bytes = 65536) {
  sound <- function() {
    is.null(private_file_problem(file, source_root, max_bytes)) && is_safe_path(file)
  }
  look <- function() list(file_identity(file), file.info(file)[c("size", "mtime", "ctime")])
  tryCatch(
    {
      if (!sound()) stop("unsafe")
      before <- look()
      lines <- trimws(readLines(file, warn = FALSE))
      if (!sound() || !identical(look(), before)) stop("changed")
      lines
    },
    error = function(e) NULL, warning = function(w) NULL
  )
}
