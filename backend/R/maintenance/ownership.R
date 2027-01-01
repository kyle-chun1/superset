# Who may change the database outside of synchronization. There is one owner for everything: the
# process lock and the fence of R/sync/coordinator.R. So a backup, deletion, redaction, check,
# restoration and synchronization can never run at the same time.

# Run `fn(con)` as the only owner. The new fence stops every write of an earlier owner. The lock
# is what counts from then on, so a long step needs no heartbeat.
with_maintenance <- function(path, fn, suspended = character()) {
  release <- take_process_lock(paste0(path, ".sync-lock"))
  if (is.null(release)) maintenance_abort("busy")
  on.exit(release())
  present <- read_suspension(path)
  if (!is.null(present) && !present$reason %in% suspended) maintenance_abort("suspended")
  clean_maintenance_folders(path)
  stop_if_damaged(path, with_database(path, suspended_too = TRUE, function(con) {
    DBI::dbExecute(con, "PRAGMA fullfsync = ON")
    if (DBI::dbExistsTable(con, "sync_coordinator")) {
      fence <- ingest_transaction(con, function() {
        now <- as.numeric(Sys.time())
        lease <- db_query(con, "SELECT held, expires_at, fence FROM sync_coordinator")
        if (lease$held == 1 && lease$expires_at > now) maintenance_abort("lease_held")
        db_execute(con, "UPDATE sync_coordinator SET fence = fence + 1, held = 0")
        lease$fence + 1
      })
      attr(con, "write_guard") <- function() {
        present <- db_query(con, "SELECT fence, held FROM sync_coordinator")
        if (present$fence != fence || present$held != 0) maintenance_abort("busy")
      }
    }
    fn(con)
  }))
}

# A file can be so damaged that no check runs on it. SQLite says so in these words. And every
# database of this application has the WAL mode in its file: one without it is empty, damaged or was
# not put there by this application.
DAMAGED_FILE <- paste(
  "database disk image is malformed", "file is not a database", "unsupported file format",
  "malformed database schema", "required setting journal_mode", sep = "|"
)
says_damaged <- function(e) {
  !inherits(e, setdiff(SAFE_ERRORS, "superset_database_error")) &&
    grepl(DAMAGED_FILE, conditionMessage(e))
}
stop_if_damaged <- function(path, code) {
  tryCatch(code, error = function(e) {
    if (says_damaged(e)) {
      suspend_database(path, "access", "structure_damaged")
      maintenance_abort("structure_damaged")
    }
    stop(e)
  })
}

# ---- Private folders -----------------------------------------------------------------

# Unencrypted copies exist only here: beside the database, so on the same protected disk, and
# only while a command runs. The owner of the lock removes what an interrupted one left behind.
maintenance_folder_name <- function(path) paste0(basename(path), ".work-")

with_private_folder <- function(path, fn) {
  id <- paste(as.character(openssl::rand_bytes(8)), collapse = "")
  folder <- file.path(dirname(path), paste0(maintenance_folder_name(path), id))
  old <- Sys.umask("077")
  on.exit(Sys.umask(old))
  if (!dir.create(folder, showWarnings = FALSE, mode = "0700")) maintenance_abort("tool_failed")
  on.exit(unlink(folder, recursive = TRUE), add = TRUE)
  fn(folder)
}

clean_maintenance_folders <- function(path) {
  found <- list.files(dirname(path), all.files = TRUE, no.. = TRUE)
  prefix <- maintenance_folder_name(path)
  own <- found[startsWith(found, prefix) & grepl("^[0-9a-f]{16}$", substring(
    found, nchar(prefix) + 1
  ))]
  folders <- file.path(dirname(path), own)
  # unlink() does not follow links, and a link with this name is not ours.
  folders <- folders[!nzchar(Sys.readlink(folders)) & dir.exists(folders)]
  unlink(folders, recursive = TRUE)
  invisible(length(folders))
}

# ---- Facts about the database ----------------------------------------------------------

random_id <- function() {
  hex <- as.character(openssl::rand_bytes(16))
  hex[7] <- paste0("4", substr(hex[7], 2, 2))
  hex[9] <- paste0(c("8", "9", "a", "b")[strtoi(substr(hex[9], 1, 1), 16L) %% 4 + 1],
                   substr(hex[9], 2, 2))
  parts <- list(1:4, 5:6, 7:8, 9:10, 11:16)
  paste(vapply(parts, function(i) paste(hex[i], collapse = ""), ""), collapse = "-")
}

# Changes when a restored database takes the place of this one. See R/sync/stages.R.
database_instance <- function(con) {
  known <- get_metadata(con, "instance")
  if (is.na(known)) {
    set_metadata_once(con, "instance", random_id())
    known <- get_metadata(con, "instance")
  }
  known
}

set_metadata <- function(con, key, value) {
  db_execute(
    con, "INSERT INTO app_metadata (key, value) VALUES (?, ?)
          ON CONFLICT (key) DO UPDATE SET value = excluded.value", key, value
  )
}

holds_personal_data <- function(con) {
  tables <- intersect(
    c("raw_records", "core_observations", "meta_deletion_suppressions"), DBI::dbListTables(con)
  )
  any(vapply(tables, function(table) {
    nrow(DBI::dbGetQuery(con, sprintf("SELECT 1 FROM %s LIMIT 1", table))) > 0
  }, TRUE))
}
