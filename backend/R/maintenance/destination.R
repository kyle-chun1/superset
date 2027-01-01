# The folder on another physical disk that holds the encrypted backups and ledgers. It is set up
# once and gets a random number, which the database remembers. So a disk that is not connected,
# another disk with the same name, or an empty folder in its place is never written to.

DESTINATION_FILE <- "superset-backup-destination.json"
DESTINATION_FORMAT <- "superset-backup-destination/1"
# What stays free on every disk after a command.
SPACE_RESERVE <- 1024^3

# `disk_confirmed`: the owner says that the disk is a separate one. It counts only if the system
# cannot tell, never against it.
set_up_destination <- function(con, config, backup, source_root, disk_confirmed = FALSE) {
  dir <- destination_folder(backup, source_root)
  known <- get_metadata(con, "backup_destination")
  present <- read_destination(dir)
  if (!is.null(present)) {
    if (!identical(present$id, known)) maintenance_abort("destination_used")
    return(present)
  }
  if (length(list.files(dir, pattern = "^superset-(backup|ledger)-")) > 0) {
    maintenance_abort("destination_used")
  }
  separate <- on_separate_disks(dir, dirname(config$db_path))
  independence <- if (config$environment == "test") {
    # A test database can only lie in the temporary folder. See resolve_db_path().
    "synthetic"
  } else if (isTRUE(separate)) {
    "shown"
  } else if (isFALSE(separate)) {
    maintenance_abort("destination_not_separate")
  } else if (disk_confirmed) {
    "confirmed_by_owner"
  } else {
    maintenance_abort("destination_unverified")
  }
  place <- list(
    format = DESTINATION_FORMAT, id = random_id(), independence = independence,
    created_at = utc_now()
  )
  write_private_json(place, file.path(dir, DESTINATION_FILE))
  ingest_transaction(con, function() set_metadata(con, "backup_destination", place$id))
  place
}

# The path of the destination, checked anew for each command. `con` is NULL if there is no
# database any more, for a restoration.
open_destination <- function(con, config, backup, source_root) {
  dir <- destination_folder(backup, source_root)
  present <- read_destination(dir)
  if (is.null(present)) maintenance_abort("destination_missing")
  if (!is.null(con)) {
    known <- get_metadata(con, "backup_destination")
    if (is.na(known)) maintenance_abort("destination_unset")
    if (known != present$id) maintenance_abort("destination_missing")
  }
  if (config$environment != "test") {
    if (identical(present$independence, "synthetic")) maintenance_abort("destination_unverified")
    separate <- on_separate_disks(dir, dirname(config$db_path))
    if (isFALSE(separate)) maintenance_abort("destination_not_separate")
    if (is.na(separate) && !identical(present$independence, "confirmed_by_owner")) {
      maintenance_abort("destination_unverified")
    }
  }
  dir
}

destination_folder <- function(backup, source_root) {
  if (!is.null(backup$problem)) config_error(backup$problem)
  dir <- backup$dir
  if (is.null(dir)) maintenance_abort("destination_unset")
  if (!dir.exists(dir)) maintenance_abort("destination_missing")
  info <- file.info(dir, extra_cols = TRUE)
  inside <- startsWith(
    paste0(normalizePath(dir), "/"), paste0(normalizePath(source_root), "/")
  )
  # A path with a link in it could lead to another place tomorrow.
  if (!identical(normalizePath(dir), sub("/+$", "", dir)) || inside ||
        !identical(info$uname, Sys.info()[["effective_user"]])) {
    maintenance_abort("destination_unsafe")
  }
  normalizePath(dir)
}

read_destination <- function(dir) {
  file <- file.path(dir, DESTINATION_FILE)
  if (!is_plain_file(file)) {
    return(NULL)
  }
  found <- tryCatch(jsonlite::fromJSON(file), error = function(e) NULL)
  if (is.list(found) && identical(found$format, DESTINATION_FORMAT) && is.character(found$id)) {
    found
  }
}

is_plain_file <- function(file) {
  file.exists(file) & !dir.exists(file) & !nzchar(Sys.readlink(file)) %in% TRUE
}

require_space <- function(dir, bytes) {
  if (free_bytes(dir) < bytes + SPACE_RESERVE) maintenance_abort("space_low")
}

# ---- Physical disks ------------------------------------------------------------------

# TRUE, FALSE, or NA if the system does not say. Two partitions of one disk are one disk, and
# nothing can be said about a disk image or a network drive.
on_separate_disks <- function(one, other, disks = physical_disks) {
  first <- disks(one)
  second <- disks(other)
  if (length(first) == 0 || length(second) == 0 || anyNA(c(first, second))) {
    return(NA)
  }
  length(intersect(first, second)) == 0
}

physical_disks <- function(path) {
  tryCatch(
    if (Sys.info()[["sysname"]] == "Darwin") mac_disks(path) else linux_disks(path),
    error = function(e) NA_character_
  )
}

run_tool <- function(...) {
  processx::run(..., timeout = 60, env = c(LC_ALL = "C", PATH = "/usr/bin:/bin:/usr/sbin:/sbin"))
}

mac_disks <- function(path) {
  about <- function(device) {
    folder <- tempfile("disk-")
    on.exit(unlink(folder))
    writeLines(run_tool("diskutil", c("info", "-plist", device))$stdout, folder)
    jsonlite::parse_json(run_tool("plutil", c("-convert", "json", "-o", "-", folder))$stdout)
  }
  line <- utils::tail(strsplit(run_tool("df", c("-P", path))$stdout, "\n")[[1]], 1)
  device <- sub(" .*", "", line)
  if (!startsWith(device, "/dev/")) {
    return(NA_character_)
  }
  volume <- about(device)
  stores <- unlist(lapply(volume$APFSPhysicalStores, `[[`, "APFSPhysicalStore"))
  disks <- if (length(stores) > 0) sub("s[0-9]+$", "", stores) else volume$ParentWholeDisk
  image <- vapply(disks, function(disk) {
    identical(about(disk)$BusProtocol, "Disk Image")
  }, TRUE)
  if (any(image)) NA_character_ else unique(unname(disks))
}

linux_disks <- function(path) {
  device <- trimws(run_tool("findmnt", c("-no", "SOURCE", "-T", path))$stdout)
  device <- sub("\\[.*", "", device)
  if (!startsWith(device, "/dev/")) {
    return(NA_character_)
  }
  # The device and everything it lies on, for example a disk below an encrypted volume.
  found <- strsplit(trimws(run_tool("lsblk", c("-nsro", "NAME,TYPE", device))$stdout), "\n")[[1]]
  parts <- strsplit(found, " ", fixed = TRUE)
  kind <- vapply(parts, `[`, "", 2)
  if (any(kind == "loop") || !any(kind == "disk")) {
    return(NA_character_)
  }
  unique(vapply(parts[kind == "disk"], `[`, "", 1))
}
