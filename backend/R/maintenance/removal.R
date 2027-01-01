# Removal of whole files: backups that are old enough, backups that still hold deleted data, and
# unencrypted copies from before. Each needs a preview and its confirmation.

# `which` is "expired", "affected" or "leftover".
preview_removal <- function(con, config, backup, source_root, which) {
  if (which == "leftover") {
    files <- leftover_copies(config$db_path)
    found <- data.frame(name = basename(files), bytes = file.size(files))
    replacement <- replacement_backup(con, config, backup, source_root)
    hashes <- vapply(files, file_sha256, "")
  } else {
    dir <- open_destination(con, config, backup, source_root)
    found <- if (which == "expired") expired_backups(con, dir) else affected_backups(con, dir)
    replacement <- replacement_backup(con, config, backup, source_root, found$backup_id)
    hashes <- found$sha256
  }
  if (nrow(found) == 0) maintenance_abort("nothing_to_remove")
  preview <- list(
    kind = paste0("removal_", which), files = found[c("name", "bytes")],
    replacement = replacement$name,
    counts = list(files = nrow(found), bytes = sum(found$bytes))
  )
  preview <- with_confirmation(con, preview, list(found$name, unname(hashes), replacement$sha256))
  preview$found <- found
  preview$about <- replacement
  preview
}

# The newest whole backup that is not among those to remove and that has every present deletion.
replacement_backup <- function(con, config, backup, source_root, except = character()) {
  dir <- open_destination(con, config, backup, source_root)
  newest <- db_query(con, "SELECT max(generation) AS n FROM meta_deletions")$n
  found <- list_backups(dir)
  found <- found[found$sound & !found$backup_id %in% except &
                   found$ledger_generation >= max(0, newest, na.rm = TRUE), ]
  found <- found[vapply(seq_len(nrow(found)), function(row) {
    backup_intact(dir, as.list(found[row, ]))
  }, TRUE), ]
  if (nrow(found) == 0) maintenance_abort("no_replacement")
  as.list(found[1, ])
}

remove_files <- function(con, config, backup, source_root, which, confirmation) {
  if (nrow(open_deletions(con)) > 0) maintenance_abort("privacy_pending")
  preview <- preview_removal(con, config, backup, source_root, which)
  require_confirmation(preview, confirmation)
  if (which != "leftover") {
    held <- db_query(con, "SELECT backup_id FROM meta_backups WHERE held_for IS NOT NULL")$backup_id
    if (any(preview$found$backup_id %in% held)) maintenance_abort("backup_held")
    dir <- open_destination(con, config, backup, source_root)
    remove_backups(con, dir, preview$found, preview$about)
  } else {
    files <- leftover_copies(config$db_path)
    unlink(files)
    if (any(file.exists(files))) maintenance_abort("tool_failed")
    unlink(restore_folder(config$db_path), recursive = TRUE)
    folders <- unique(dirname(files))
    sync_to_disk(c(dirname(config$db_path), folders[dir.exists(folders)]))
  }
  preview$counts
}

# Unencrypted copies that earlier versions and restorations have left beside the database: whole
# files with names that only this application gives. Also a restoration that was prepared and then
# not wanted.
leftover_copies <- function(path) {
  beside <- list.files(dirname(path), full.names = TRUE)
  name <- basename(path)
  replaced <- beside[startsWith(basename(beside), paste0(name, ".replaced-")) & grepl(
    "^[0-9]{8}T[0-9]{6}Z(-[0-9a-f]{8})?(-wal|-shm)?$",
    substring(basename(beside), nchar(name) + nchar(".replaced-") + 1)
  )]
  old <- list.files(file.path(dirname(path), MIGRATION_COPIES), "[.]sqlite(-wal|-shm)?$",
                    full.names = TRUE)
  prepared <- list.files(restore_folder(path), full.names = TRUE, recursive = TRUE)
  files <- c(replaced, old, prepared)
  files[is_plain_file(files)]
}
