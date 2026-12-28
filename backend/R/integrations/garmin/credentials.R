# A credential provider is a function that returns the API key when called. The
# token manager calls it only when it needs a new access token.

GARMIN_KEY_MAX_BYTES <- 4096

# Read on each use rather than kept in memory, so replacing the file is enough
# to change the key. `source_root` is the repository, where a key is refused.
garmin_file_credentials <- function(path, source_root) {
  force(path)
  force(source_root)
  function() {
    problem <- private_file_problem(path, source_root, GARMIN_KEY_MAX_BYTES)
    if (!is.null(problem)) {
      garmin_abort(paste0("credential_", problem))
    }
    bytes <- tryCatch(
      suppressWarnings(readBin(path, "raw", GARMIN_KEY_MAX_BYTES + 1)),
      error = function(e) garmin_abort("credential_invalid")
    )
    if (length(bytes) > GARMIN_KEY_MAX_BYTES || any(bytes == 0)) {
      garmin_abort("credential_invalid")
    }
    key <- gsub("^[ \t\r\n]+|[ \t\r\n]+$", "", rawToChar(bytes), useBytes = TRUE)
    # Garmin does not document the key's format. Printable ASCII without spaces
    # is the most that is safe to place in a header.
    if (!grepl("^[!-~]+$", key, useBytes = TRUE)) {
      garmin_abort("credential_invalid")
    }
    key
  }
}

# Check a file only its owner may use, without opening it. The answer is "missing",
# "invalid" or, when it is acceptable, NULL. The checks and the later read are separate
# steps, so they guard against mistakes and not against another program that is already
# running as the same user.
private_file_problem <- function(path, source_root, max_bytes) {
  if (is.null(path)) {
    return("missing")
  }
  link <- Sys.readlink(path)
  if (!is.na(link) && nzchar(link)) {
    return("invalid")
  }
  info <- file.info(path, extra_cols = TRUE)
  if (is.na(info$size)) {
    return("missing")
  }
  folder <- normalizePath(dirname(path), mustWork = TRUE)
  root <- normalizePath(source_root, mustWork = TRUE)
  shared <- function(mode, mask) bitwAnd(as.integer(mode), strtoi(mask, 8L)) != 0
  unsafe <- c(
    info$isdir,
    info$size == 0 || info$size > max_bytes,
    shared(info$mode, "077"),
    !identical(info$uname, Sys.info()[["effective_user"]]),
    shared(file.info(folder)$mode, "022"),
    startsWith(paste0(folder, "/"), paste0(root, "/"))
  )
  if (!isFALSE(any(unsafe))) "invalid" else NULL
}
