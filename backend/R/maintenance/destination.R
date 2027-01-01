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
    return(complete_destination(con, config, backup, dir, present))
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
  # A new disk in place of an old one changes neither the approved keys nor the list of deletions.
  # The next backup writes the ledger there.
  usable_recipients(backup)
  if (!get_metadata(con, "backup_recipients") %in% c(NA, recipients_pin(backup))) {
    maintenance_abort("recipients_unapproved")
  }
  problem <- anchor_problem(con)
  if (!is.null(problem)) maintenance_abort(problem)
  place <- list(
    format = DESTINATION_FORMAT, id = random_id(), independence = independence,
    created_at = utc_now(), volume = destination_volume(config, dir),
    recipients = recipients_pin(backup)
  )
  write_private_json(place, file.path(dir, DESTINATION_FILE))
  if (is.null(read_anchor(config$db_path))) write_anchor(config$db_path, directives_state(con))
  pin_destination(con, place)
  place
}

# A place from before the volume and the keys were noted. What is noted is never changed here.
complete_destination <- function(con, config, backup, dir, place) {
  usable_recipients(backup)
  noted <- list(volume = destination_volume(config, dir), recipients = recipients_pin(backup))
  for (name in names(noted)) {
    known <- unique(c(place[[name]], stats::na.omit(get_metadata(con, paste0("backup_", name)))))
    if (!all(known == noted[[name]])) {
      maintenance_abort(if (name == "volume") "destination_missing" else "recipients_unapproved")
    }
  }
  if (is.null(read_anchor(config$db_path)) && directives_state(con)$generation == 0) {
    write_anchor(config$db_path, directives_state(con))
  }
  place[names(noted)] <- noted
  write_private_json(place, file.path(dir, DESTINATION_FILE))
  pin_destination(con, place)
  place
}

pin_destination <- function(con, place) {
  ingest_transaction(con, function() {
    set_metadata(con, "backup_destination", place$id)
    set_metadata(con, "backup_volume", place$volume)
    set_metadata(con, "backup_recipients", place$recipients)
  })
}

destination_volume <- function(config, dir) {
  if (config$environment == "test") {
    return("synthetic")
  }
  facts <- volume_facts(dir)
  if (is.na(facts$id)) maintenance_abort("destination_unverified")
  # Otherwise every account of the computer counts as the owner of every file there.
  if (!isTRUE(facts$owners)) maintenance_abort("destination_ownerless")
  facts$id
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
  # The file could have been copied to another disk. NA: set up by an earlier version. If the
  # database is lost too, nobody knows the volume, and the ledger and the receipt have to do.
  volumes <- c(present$volume, if (!is.null(con)) get_metadata(con, "backup_volume"))
  if (anyNA(volumes)) maintenance_abort("destination_unset")
  if (any(volumes != destination_volume(config, dir))) maintenance_abort("destination_missing")
  if (config$environment != "test") {
    if (identical(present$independence, "synthetic")) maintenance_abort("destination_unverified")
    separate <- on_separate_disks(dir, dirname(config$db_path))
    if (isFALSE(separate)) maintenance_abort("destination_not_separate")
    if (is.na(separate) && !identical(present$independence, "confirmed_by_owner")) {
      maintenance_abort("destination_unverified")
    }
  }
  # So that confirm_destination() can tell later whether this name still leads to the same folder.
  structure(dir, folder = file_identity(dir))
}

# What a restored database will know about the place and the keys. The description on the disk is
# not encrypted, so the keys are those of the active database. Without one they are the configured
# ones, which the owner sees before confirming.
restored_place <- function(con, config, backup, dir) {
  place <- read_destination(dir)
  if (is.null(con)) {
    usable_recipients(backup)
    approved <- recipients_pin(backup)
    fits <- is.null(place$recipients) || identical(place$recipients, approved)
  } else {
    approved <- get_metadata(con, "backup_recipients")
    fits <- identical(place$recipients, approved)
  }
  if (!fits) maintenance_abort("recipients_unapproved")
  place$recipients <- approved
  place$volume <- destination_volume(config, dir)
  place
}

# Right before and after something gets its final name there.
confirm_destination <- function(dir) {
  known <- attr(dir, "folder")
  if (is.null(known) || is.na(known) || !identical(file_identity(dir), known)) {
    maintenance_abort("destination_missing")
  }
}

destination_folder <- function(backup, source_root) {
  if (!is.null(backup$problem)) config_error(backup$problem)
  dir <- backup$dir
  if (is.null(dir)) maintenance_abort("destination_unset")
  if (!dir.exists(dir)) maintenance_abort("destination_missing")
  inside <- startsWith(
    paste0(normalizePath(dir), "/"), paste0(normalizePath(source_root), "/")
  )
  owner <- file.info(dir, extra_cols = TRUE)$uname
  # A path with a link in it, or one that others can change, could lead to another place tomorrow.
  if (!is_safe_path(dir) || inside || !identical(owner, Sys.info()[["effective_user"]])) {
    maintenance_abort("destination_unsafe")
  }
  normalizePath(dir)
}

read_destination <- function(dir) {
  file <- file.path(dir, DESTINATION_FILE)
  if (!is_plain_file(file) || !is_safe_path(file)) {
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

# ---- The approved keys ---------------------------------------------------------------

# The whole hash of both keys, in an order that does not depend on the file.
recipients_pin <- function(backup) {
  paste(sort(vapply(backup$recipients, sha256_text, ""), method = "radix"), collapse = ",")
}

usable_recipients <- function(backup) {
  if (!is.null(backup$problem)) config_error(backup$problem)
  keys <- backup$recipients
  if (length(keys) != 2 || keys[1] == keys[2] || !all(vapply(keys, recipient_usable, TRUE))) {
    maintenance_abort("recipients_invalid")
  }
}

# The keys in memory are the ones that are used. They have to be those that the owner has approved,
# as the database and the disk have noted it. Only rotate_recipients() changes that.
check_recipients <- function(con, backup, dir) {
  usable_recipients(backup)
  pin <- recipients_pin(backup)
  if (!identical(get_metadata(con, "backup_recipients"), pin) ||
        !identical(read_destination(dir)$recipients, pin)) {
    maintenance_abort("recipients_unapproved")
  }
}

# Other keys, after both private identities have opened something that was encrypted for them. What
# was made for the old keys stays as it is, and still needs them. Without a confirmation this is a
# preview. It can be repeated after an interruption.
rotate_recipients <- function(con, config, backup, source_root, rules, migrations_dir, identities,
                              confirmation = NULL) {
  dir <- open_destination(con, config, backup, source_root)
  usable_recipients(backup)
  if (nrow(open_deletions(con)) > 0) maintenance_abort("privacy_pending")
  settle_anchor(con, dir)
  prove_identities(config, backup, source_root, identities)
  old <- get_metadata(con, "backup_recipients")
  new <- recipients_pin(backup)
  short <- function(pin) substr(strsplit(pin, ",", fixed = TRUE)[[1]], 1, 16)
  preview <- with_confirmation(con, list(
    kind = "rotation", approved_now = short(old), approved_then = short(new), counts = list(),
    older_backups_need_the_old_identities = nrow(list_backups(dir))
  ), list(old, new))
  if (is.null(confirmation)) {
    return(preview)
  }
  require_confirmation(preview, confirmation)
  place <- read_destination(dir)
  place$recipients <- new
  write_private_json(place, file.path(dir, DESTINATION_FILE))
  ingest_transaction(con, function() set_metadata(con, "backup_recipients", new))
  about <- create_backup(con, config, backup, source_root)
  for (identity in identities) {
    test_restore(con, config, backup, source_root, rules, migrations_dir, identity, about$name)
  }
  list(backup = about$name, restore_tests = length(identities),
       ledger_receipt = ledger_receipt(ledger_head(con)))
}

# Each identity belongs to one of the two keys, and really opens what is encrypted for both.
prove_identities <- function(config, backup, source_root, identities) {
  found <- vapply(identities, identity_recipient, "", source_root = source_root)
  if (!setequal(found, backup$recipients)) maintenance_abort("identity_differs")
  sample <- openssl::rand_bytes(32)
  with_private_folder(config$db_path, function(folder) {
    file <- file.path(folder, "sample.age")
    encrypt_stream(backup$recipients, file, function(out) writeBin(sample, out))
    for (identity in identities) {
      opened <- decrypt_stream(identity, file, function(input) readBin(input, "raw", 64))
      if (!identical(as.raw(opened), as.raw(sample))) maintenance_abort("identity_differs")
    }
  })
}
