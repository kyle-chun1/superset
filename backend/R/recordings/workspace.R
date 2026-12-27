# A private folder for one original file while it is being read. It lies in the system's
# temporary area, which is not backed up. The folder is flat and holds one known file, so
# cleaning up never needs a recursive delete and never follows a link.

WORKSPACE_PREFIX <- "superset-original-"
WORKSPACE_FILE <- "download"
# A run lasts 10 minutes at most. An older folder is a leftover, even if its process
# number is in use again.
WORKSPACE_MAX_AGE_SECONDS <- 3600

# `base` is an argument for tests only. No setting reaches it.
open_workspace <- function(base = dirname(tempdir()), source_root = "..") {
  base <- check_workspace_base(base, source_root)
  if (any(workspace_folders(base)$active)) {
    config_error("Another run is reading an original file. Wait until it has finished.")
  }
  id <- paste(as.character(openssl::rand_bytes(8)), collapse = "")
  path <- file.path(base, sprintf("%s%d-%s", WORKSPACE_PREFIX, Sys.getpid(), id))
  file <- file.path(path, WORKSPACE_FILE)
  old <- Sys.umask("077")
  on.exit(Sys.umask(old))
  if (!dir.create(path, showWarnings = FALSE, mode = "0700") || !file.create(file)) {
    config_error("A private temporary folder could not be created.")
  }
  private <- identical(as.character(file.info(c(path, file))$mode), c("700", "600"))
  if (!private) {
    remove_workspace(path)
    config_error("A private temporary folder could not be created.")
  }
  list(path = path, file = file, close = function() remove_workspace(path))
}

# The folder must be the system's own temporary area, and never part of the repository.
check_workspace_base <- function(base, source_root) {
  info <- file.info(base, extra_cols = TRUE)
  if (!isTRUE(info$isdir)) config_error("There is no usable temporary folder.")
  base <- normalizePath(base)
  root <- normalizePath(source_root)
  mode <- as.integer(info$mode)
  mine <- identical(info$uname, Sys.info()[["effective_user"]])
  # Others may write to a shared folder only if they cannot replace what is in it.
  shared <- bitwAnd(mode, strtoi("022", 8L)) != 0
  sticky <- bitwAnd(mode, strtoi("1000", 8L)) != 0
  if (startsWith(paste0(base, "/"), paste0(root, "/")) || !(sticky || (mine && !shared))) {
    config_error("The temporary folder is not safe for original files.")
  }
  base
}

# Folders that this application made and this user owns. Links are left alone.
workspace_folders <- function(base) {
  paths <- list.files(
    base, pattern = sprintf("^%s[0-9]+-[0-9a-f]{16}$", WORKSPACE_PREFIX), full.names = TRUE
  )
  info <- file.info(paths, extra_cols = TRUE)
  links <- Sys.readlink(paths)
  own <- info$isdir %in% TRUE & !is.na(links) & !nzchar(links) &
    info$uname %in% Sys.info()[["effective_user"]]
  pid <- as.integer(sub(sprintf("^%s([0-9]+)-.*", WORKSPACE_PREFIX), "\\1", basename(paths)))
  age <- as.numeric(difftime(Sys.time(), info$mtime, units = "secs"))
  active <- pid %in% ps::ps_pids() & age < WORKSPACE_MAX_AGE_SECONDS
  data.frame(path = paths, active = active)[own, ]
}

# Remove what an interrupted run left behind. Returns how many folders were found and
# how many of those are gone.
clean_workspaces <- function(base = dirname(tempdir()), source_root = "..") {
  folders <- workspace_folders(check_workspace_base(base, source_root))
  old <- folders$path[!folders$active]
  removed <- vapply(old, remove_workspace, logical(1))
  list(found = length(old), removed = sum(removed))
}

# TRUE if the folder no longer exists. Anything unexpected inside is left in place, and
# then the folder is too.
remove_workspace <- function(path) {
  file <- file.path(path, WORKSPACE_FILE)
  # unlink() removes a link itself and not its target.
  unlink(file, recursive = FALSE)
  suppressWarnings(file.remove(path))
  !dir.exists(path)
}

# Receives a download piece by piece into an existing private file. Without close(TRUE), the
# file ends up empty.
file_sink <- function(file) {
  out <- NULL
  list(
    write = function(bytes) {
      if (is.null(out)) out <<- file(file, "wb") # nolint: assignment_linter.
      writeBin(bytes, out)
    },
    close = function(complete) {
      if (!is.null(out)) close(out)
      out <<- NULL # nolint: assignment_linter.
      if (!complete) close(file(file, "wb"))
    }
  )
}
