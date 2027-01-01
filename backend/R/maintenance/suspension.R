# A small file beside the database that stops its use. It is no table, because it has to work when
# the database is damaged or is being replaced.
#
# - "writes": no synchronization, backup, deletion or redaction. Reading goes on.
# - "access": nothing opens the database, except the commands that check or repair it.

suspension_file <- function(path) paste0(path, ".suspended")

# NULL if nothing is suspended. A file that cannot be read suspends everything.
read_suspension <- function(path) {
  file <- suspension_file(path)
  if (!file.exists(file)) {
    return(NULL)
  }
  found <- tryCatch(
    jsonlite::fromJSON(file, simplifyVector = TRUE), error = function(e) NULL,
    warning = function(w) NULL
  )
  known <- is.list(found) && isTRUE(found$scope %in% c("writes", "access"))
  if (known) found else list(scope = "access", reason = "unreadable")
}

# Never weaker than what is there already.
suspend_database <- function(path, scope, reason, ...) {
  present <- read_suspension(path)
  if (!is.null(present) && present$scope == "access" && scope == "writes") {
    return(invisible())
  }
  write_private_json(
    list(scope = scope, reason = reason, since = utc_now(), ...), suspension_file(path)
  )
}

lift_suspension <- function(path, reasons) {
  present <- read_suspension(path)
  if (!is.null(present) && present$reason %in% reasons) {
    unlink(suspension_file(path))
    sync_to_disk(dirname(path))
  }
  invisible()
}

# Written beside the final name first, so that nobody ever sees half of it.
write_private_json <- function(value, file) {
  old <- Sys.umask("077")
  on.exit(Sys.umask(old))
  partial <- paste0(file, ".partial")
  writeLines(jsonlite::toJSON(value, auto_unbox = TRUE, null = "null", digits = NA), partial)
  sync_to_disk(partial)
  if (!file.rename(partial, file)) maintenance_abort("tool_failed")
  sync_to_disk(dirname(file))
  invisible(file)
}

# Wait until the disk itself has these files and folders. R cannot do that. Node can, and on
# macOS it also empties the cache of the disk. Some file systems of external disks do not know
# this for folders, which is no error.
SYNC_SCRIPT <- "
const fs = require('node:fs')
for (const path of process.argv.slice(1)) {
  const file = fs.openSync(path, 'r')
  try { fs.fsyncSync(file) } catch (error) {
    if (!fs.fstatSync(file).isDirectory()) throw error
  } finally { fs.closeSync(file) }
}"
sync_to_disk <- function(paths) {
  done <- tryCatch(
    processx::run(
      "node", c("-e", SYNC_SCRIPT, "--", paths), error_on_status = FALSE, timeout = 600,
      env = c(PATH = Sys.getenv("PATH"))
    )$status,
    error = function(e) 1L
  )
  if (!identical(done, 0L)) maintenance_abort("tool_failed")
}
