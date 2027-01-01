# Every failure of backup, restoration, deletion, redaction and checks has one of these codes
# and a fixed text. A message never holds a path, an identifier, a key or a library's text.
MAINTENANCE_ERRORS <- list(
  busy = "A synchronization or another maintenance command is running. Try again later.",
  lease_held = "The last synchronization ended without cleaning up. Try again in a few minutes.",
  suspended = "The database is suspended after a failed check. Run status.",
  not_ready = "The database is not ready. Run: make db-init",
  age_missing = "The program age is not installed.",
  recipients_invalid = "Two different, usable public keys are needed for backups.",
  recipients_unapproved = paste(
    "These are not the public keys that were approved for this database.",
    "See the part on other keys in docs/backup-and-recovery.md."
  ),
  identity_differs = "The two identities do not belong to the two public keys in the settings.",
  encryption_failed = "The encryption failed. Nothing was published.",
  structure_damaged =
    "The database file is damaged. Nothing uses it until it is restored. Nothing was repaired.",
  decryption_failed = "The file cannot be decrypted with this identity, or it is damaged.",
  identity_unsafe = "The identity file must be yours alone (chmod 600) and outside the repository.",
  destination_unset = "No place for backups is set up. See docs/backup-and-recovery.md.",
  destination_missing = "The backup disk is not connected, or it is not the one that was set up.",
  destination_unsafe =
    "The place for backups is not a plain folder with a direct path that only you can change.",
  destination_ownerless = paste(
    "The system ignores who owns the files on the backup disk.",
    "See the part on setting up in docs/backup-and-recovery.md."
  ),
  destination_not_separate = "The place for backups is on the same physical disk as the database.",
  destination_unverified = "It cannot be shown that the backup disk is a separate physical disk.",
  destination_used = "The place for backups already belongs to another database.",
  space_low = "There is not enough free disk space. Nothing was changed.",
  too_large = "The database is too large for this version of the backup format.",
  snapshot_damaged = "The copy for the backup fails its checks. The database needs a full check.",
  verification_failed = "What was written to the backup disk differs from what was sent.",
  backup_unknown = "There is no such backup on the backup disk.",
  backup_damaged = "The backup is damaged or incomplete.",
  archive_invalid = "The backup contains something that is not allowed.",
  schema_newer = "The backup was made by a newer version of superset.",
  environment_differs = "The backup belongs to another environment.",
  ledger_incomplete = paste(
    "The list of deletions in the database is damaged, so it was not written to the backup disk.",
    "See the part on a damaged list in docs/backup-and-recovery.md."
  ),
  ledger_missing = "The newest deletion ledger cannot be found. Nothing is restored without it.",
  ledger_inconsistent = "The deletion ledger does not match the database or has gaps.",
  ledger_expected =
    "The database is not readable. State the receipt of the newest ledger that you know.",
  ledger_unproven = paste(
    "The file that says which deletions are complete is missing or damaged. Run verify-ledger."
  ),
  ledger_pending = "A change of the list of deletions was interrupted. Run resume first.",
  receipt_invalid = "This is not a receipt of a ledger, such as 3-0123456789abcdef.",
  privacy_pending = "A deletion or redaction has begun and is not finished. Run resume first.",
  privacy_failed = "Something that should be deleted is still there. The operation stays open.",
  nothing_to_remove = "There is nothing to remove.",
  nothing_selected = "The list selects nothing that is stored.",
  redaction_unsupported = "This field cannot be removed safely with this version.",
  redaction_none = "Nothing that is stored has a field that the present policy does not allow.",
  confirmation_differs = "The confirmation does not fit what is there now. Look at a new preview.",
  no_replacement = "There is no newer verified backup, so nothing is removed.",
  backup_held = "One of these backups is still needed for something that is not finished.",
  restore_unprepared = "No restoration is prepared, or it has changed. Prepare it again.",
  file_changed = "A file changed while it was used.",
  tool_failed = "A system program that is needed failed.",
  stage_invalid = "The file for the stage is not valid. It needs every setting, within its limits.",
  stage_not_ready = "Not everything that the stage needs is in place. See the preview.",
  stage_not_finished = "This stage has not ended in an orderly way, so there is nothing to accept.",
  recovery_not_needed = "Nothing was stopped after a restoration.",
  recovery_too_early = "Requests of the last 24 hours may still count. Try again later.",
  unexpected = "The command failed unexpectedly. No details are shown, to protect your data."
)

maintenance_abort <- function(code) {
  stop(structure(
    class = c(paste0("maintenance_", code), "maintenance_error", "error", "condition"),
    list(message = MAINTENANCE_ERRORS[[code]], call = NULL, code = code)
  ))
}

# Errors with a fixed text of this application. Everything else can quote data.
SAFE_ERRORS <- c(
  "superset_config_error", "superset_database_error", "garmin_error", "ingest_error", "sync_stop",
  "maintenance_error"
)

# What a log or a person may see of any error.
safe_reason <- function(error) {
  if (inherits(error, SAFE_ERRORS)) conditionMessage(error) else "unexpected_error"
}
