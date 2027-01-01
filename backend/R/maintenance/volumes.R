# What the system says about the volume under a folder: which one it is, on which physical disks it
# lies, and whether it is encrypted. Each volume is asked for itself: that FileVault is on says
# nothing about an external disk. `owners` is whether the owner and mode of a file mean
# anything there, which macOS can turn off. NA means that the system does not say, and never counts
# as good.

UNKNOWN_VOLUME <- list(id = NA_character_, disks = NA_character_, encrypted = NA, owners = NA)

volume_facts <- function(path) {
  tryCatch(
    if (Sys.info()[["sysname"]] == "Darwin") mac_volume(path) else linux_volume(path),
    error = function(e) UNKNOWN_VOLUME
  )
}
physical_disks <- function(path) volume_facts(path)$disks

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

run_tool <- function(...) {
  processx::run(..., timeout = 60, env = c(LC_ALL = "C", PATH = "/usr/bin:/bin:/usr/sbin:/sbin"))
}

# ---- macOS ---------------------------------------------------------------------------

mac_volume <- function(path) {
  about <- function(...) {
    folder <- tempfile("disk-")
    on.exit(unlink(folder))
    writeLines(run_tool("diskutil", c(...))$stdout, folder)
    jsonlite::parse_json(run_tool("plutil", c("-convert", "json", "-o", "-", folder))$stdout)
  }
  line <- utils::tail(strsplit(run_tool("df", c("-P", path))$stdout, "\n")[[1]], 1)
  device <- sub(" .*", "", line)
  if (!startsWith(device, "/dev/")) {
    return(UNKNOWN_VOLUME)
  }
  volume <- about("info", "-plist", device)
  container <- if (identical(volume$FilesystemType, "apfs")) {
    about("apfs", "list", "-plist", volume$APFSContainerReference)
  }
  read_mac_volume(volume, container, function(disk) about("info", "-plist", disk))
}

# `volume` and `container` are the answers of diskutil, `about` gives the one for a whole disk.
read_mac_volume <- function(volume, container, about) {
  stores <- unlist(lapply(volume$APFSPhysicalStores, `[[`, "APFSPhysicalStore"))
  disks <- if (length(stores) > 0) sub("s[0-9]+$", "", stores) else volume$ParentWholeDisk
  image <- length(disks) == 0 || any(vapply(disks, function(disk) {
    identical(about(disk)$BusProtocol, "Disk Image")
  }, TRUE))
  # The container says for each of its volumes whether a password protects it. On a Mac with its own
  # encryption, "Encryption" alone can be true without one. A snapshot is not in this list.
  entries <- unlist(lapply(container$Containers, `[[`, "Volumes"), recursive = FALSE)
  entry <- Filter(function(one) {
    identical(one$DeviceIdentifier, volume$DeviceIdentifier)
  }, entries)
  encrypted <- if (image || length(entry) != 1) {
    NA
  } else if (isFALSE(entry[[1]]$FileVault)) {
    FALSE
  } else if (isTRUE(entry[[1]]$FileVault) && isFALSE(entry[[1]]$CryptoMigrationOn)) {
    TRUE
  } else {
    NA
  }
  list(
    id = c(volume$VolumeUUID, NA_character_)[1],
    disks = if (image) NA_character_ else unique(unname(disks)), encrypted = encrypted,
    owners = c(volume$GlobalPermissionsEnabled, NA)[1]
  )
}

# ---- Linux ---------------------------------------------------------------------------

linux_volume <- function(path) {
  found <- strsplit(trimws(
    run_tool("findmnt", c("-rno", "SOURCE,FSTYPE,UUID", "-T", path))$stdout
  ), " ", fixed = TRUE)[[1]]
  device <- sub("\\[.*", "", found[1])
  if (!startsWith(device, "/dev/")) {
    return(UNKNOWN_VOLUME)
  }
  # The device and everything it lies on, for example a disk below an encrypted volume.
  read_linux_volume(
    found[2], found[3], run_tool("lsblk", c("-nsro", "NAME,TYPE", device))$stdout
  )
}

read_linux_volume <- function(type, uuid, layers) {
  parts <- strsplit(strsplit(trimws(layers), "\n")[[1]], " ", fixed = TRUE)
  kind <- vapply(parts, `[`, "", 2)
  # A file, or a file system that spreads over disks that are not named here.
  if (any(kind == "loop") || !any(kind == "disk") || type %in% c("btrfs", "zfs", "overlay")) {
    return(UNKNOWN_VOLUME)
  }
  disks <- unique(vapply(parts[kind == "disk"], `[`, "", 1))
  list(
    id = c(uuid[nzchar(uuid)], NA_character_)[1], disks = disks,
    # With several disks one of them could be without protection.
    encrypted = if (!any(kind == "crypt")) FALSE else if (length(disks) == 1) TRUE else NA,
    # Others, such as exFAT, give every file to whoever is named when they are mounted.
    owners = if (type %in% c("ext2", "ext3", "ext4", "xfs", "f2fs")) TRUE else NA
  )
}

# ---- Paths ---------------------------------------------------------------------------

# Is this existing path what it says, without a link in it, and can only the owner or the system
# change it or a folder above it? In a folder like /tmp nobody can exchange the files of others.
# Access control lists are not looked at.
is_safe_path <- function(path) {
  path <- sub("(.)/+$", "\\1", path)
  if (!startsWith(path, "/") || !identical(suppressWarnings(normalizePath(path)), path)) {
    return(FALSE)
  }
  above <- path
  while (dirname(above[1]) != above[1]) above <- c(dirname(above[1]), above)
  info <- file.info(above, extra_cols = TRUE)
  mode <- as.integer(info$mode)
  shared <- bitwAnd(mode, strtoi("022", 8L)) != 0
  sticky <- bitwAnd(mode, strtoi("1000", 8L)) != 0 & info$uname == "root"
  isTRUE(all(info$uname %in% c(Sys.info()[["effective_user"]], "root") & (!shared | sticky)))
}

# Which folder or file has this name now. Another one with the same name has another text.
file_identity <- function(path) {
  format <- if (Sys.info()[["sysname"]] == "Darwin") c("-f", "%d:%i") else c("-c", "%d:%i")
  tryCatch(trimws(run_tool("stat", c(format, path))$stdout), error = function(e) NA_character_)
}
