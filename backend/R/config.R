# Centralized runtime configuration.
#
# Every setting comes from a SUPERSET_* environment variable and is validated
# once, here. The rest of the backend receives the resulting list and never
# reads the environment itself.

ENVIRONMENTS <- c("development", "test", "production")

# The backend has no authentication yet, and in production it will sit behind a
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
    db_path = resolve_db_path(read("SUPERSET_DB_PATH"), environment)
  )
}

parse_port <- function(value) {
  port <- if (grepl("^[0-9]{1,5}$", value)) as.integer(value) else NA_integer_
  if (is.na(port) || port < 1024L || port > 65535L) {
    config_error("SUPERSET_PORT must be a whole number from 1024 to 65535")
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
