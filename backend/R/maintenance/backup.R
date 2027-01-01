# Encrypted backups. A backup is one file, with a small public description beside it. It is made
# from a consistent copy of the database, checked, encrypted straight to the other disk, read
# back and only then given its final name. Nothing here needs a private identity, so making a
# backup never proves that it can be opened: only a restore test does.

BACKUP_FORMAT <- "superset-backup/1"
BACKUP_NAME <- "^superset-backup-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{8}$"
PARTIAL_PREFIX <- ".superset-partial-"
BACKUP_INTERVAL_SECONDS <- 86400
BACKUP_KEEP_DAYS <- 90
RESTORE_TEST_DAYS <- 31

# Returns the public description. `held_for` names what still needs this backup, so that it is not
# removed too early.
create_backup <- function(con, config, backup, source_root, kind = "routine",
                          held_for = NA_character_) {
  began <- proc.time()[["elapsed"]]
  dir <- open_destination(con, config, backup, source_root)
  check_recipients(con, backup, dir)
  # First of all, because what an interrupted command left behind would be in the way.
  clean_partial_files(dir)
  with_ledger <- DBI::dbExistsTable(con, "meta_ledger_generations")
  if (with_ledger) {
    if (nrow(open_deletions(con)) > 0) maintenance_abort("privacy_pending")
    # Every backup can be matched with a ledger, also when nothing was ever deleted.
    renew_ledger(con, dir, backup)
  }
  if (with_ledger && !check_structure(con, "quick")) maintenance_abort("snapshot_damaged")
  size <- database_bytes(con)
  require_space(dirname(config$db_path), size)
  require_space(dir, size)

  id <- random_id()
  about <- with_private_folder(config$db_path, function(folder) {
    snapshot <- file.path(folder, ARCHIVE_DATABASE)
    DBI::dbExecute(con, "VACUUM INTO ?", params = list(snapshot))
    manifest <- describe_snapshot(con, snapshot, id, kind, config$environment)
    publish_backup(dir, manifest, snapshot, backup$recipients)
  })
  about$seconds <- proc.time()[["elapsed"]] - began
  if (with_ledger) record_backup(con, about, held_for)
  about
}

# Check the copy completely and describe it. The description is encrypted with the copy.
describe_snapshot <- function(con, snapshot, id, kind, environment) {
  counts <- with_snapshot(snapshot, function(copy) {
    problems <- tryCatch(check_integrity(copy), superset_database_error = identity)
    if (inherits(problems, "error")) maintenance_abort("snapshot_damaged")
    table_row_counts(copy)
  })
  if (!identical(counts, table_row_counts(con))) maintenance_abort("snapshot_damaged")
  history <- applied_migrations(con)
  ledger <- ledger_head(con)
  list(
    format = BACKUP_FORMAT, backup_id = id, kind = kind, created_at = utc_now(),
    environment = environment, schema_version = max(history$version),
    migrations = as.list(stats::setNames(history$checksum, history$name)),
    sqlite_version = sqlite_version(),
    ledger = list(generation = ledger$generation, sha256 = ledger$sha256),
    database = list(bytes = file.size(snapshot), sha256 = file_sha256(snapshot)),
    rows = as.list(counts)
  )
}

# A database that is not in use. Read-only, and without the settings of the live one.
with_snapshot <- function(file, fn) {
  con <- DBI::dbConnect(
    RSQLite::SQLite(), file, flags = RSQLite::SQLITE_RO, loadable.extensions = FALSE,
    synchronous = NULL
  )
  on.exit(DBI::dbDisconnect(con))
  fn(con)
}

publish_backup <- function(dir, manifest, snapshot, recipients) {
  stamp <- gsub("[-:]", "", manifest$created_at)
  name <- sprintf("superset-backup-%s-%s", stamp, substr(manifest$backup_id, 1, 8))
  text <- as.character(jsonlite::toJSON(manifest, auto_unbox = TRUE, digits = NA, na = "null"))
  content <- archive_bytes(nchar(text, "bytes"), manifest$database$bytes)
  sent <- publish_encrypted(
    dir, name, recipients, content, function(out) write_archive(out, text, snapshot),
    # The description comes first. Without its backup it means nothing, and a backup is never
    # there without it.
    before = function(sent) {
      about <- list(
        format = BACKUP_FORMAT, backup_id = manifest$backup_id, kind = manifest$kind,
        created_at = manifest$created_at, environment = manifest$environment,
        schema_version = manifest$schema_version,
        ledger_generation = manifest$ledger$generation, bytes = sent$bytes, sha256 = sent$sha256,
        recipients = recipient_id_all(recipients)
      )
      write_private_json(about, file.path(dir, paste0(name, ".json")))
    }
  )
  c(sent$about, list(
    name = name, manifest_sha256 = sha256_text(text), ledger_sha256 = manifest$ledger$sha256
  ))
}

recipient_id_all <- function(recipients) vapply(recipients, recipient_id, "", USE.NAMES = FALSE)

# Encrypt into a file that nobody takes for a finished one, compare what the disk has with what
# must be there, and give it its name. `before(sent)` runs just before that.
publish_encrypted <- function(dir, name, recipients, content, write, before) {
  partial <- file.path(dir, paste0(PARTIAL_PREFIX, name))
  final <- file.path(dir, paste0(name, ".age"))
  on.exit(unlink(partial))
  if (file.exists(final)) maintenance_abort("destination_used")
  encrypt_stream(recipients, partial, write)
  confirm_destination(dir)
  if (file.size(partial) != age_bytes(partial, content)) maintenance_abort("verification_failed")
  sync_to_disk(partial)
  sent <- list(bytes = file.size(partial), sha256 = file_sha256(partial))
  confirm_destination(dir)
  sent$about <- before(sent)
  if (!file.rename(partial, final)) maintenance_abort("verification_failed")
  sync_to_disk(c(final, dir))
  if (file.size(final) != sent$bytes || file_sha256(final) != sent$sha256) {
    # Made a moment ago, and not what was written. It must not look like a backup.
    unlink(final)
    maintenance_abort("verification_failed")
  }
  confirm_destination(dir)
  if (!is.null(sent$about)) sent$about <- jsonlite::fromJSON(sent$about)
  sent
}

clean_partial_files <- function(dir) {
  unlink(list.files(dir, pattern = "^[.]superset-partial-", all.files = TRUE, full.names = TRUE))
  # A description whose backup never got its name.
  about <- list.files(dir, pattern = "^superset-backup-.*[.]json$")
  names <- sub("[.]json$", "", about)
  lost <- grepl(BACKUP_NAME, names) & !file.exists(file.path(dir, paste0(names, ".age")))
  unlink(file.path(dir, about[lost]))
}

record_backup <- function(con, about, held_for = NA_character_) {
  ingest_transaction(con, function() {
    db_execute(
      con, "INSERT INTO meta_backups
              (backup_id, kind, created_at, sha256, bytes, ledger_generation, seconds, held_for)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
      about$backup_id, about$kind, about$created_at, about$sha256, about$bytes,
      about$ledger_generation, about$seconds, held_for
    )
    # A backup before an upgrade can be older than these columns.
    if ("manifest_sha256" %in% DBI::dbListFields(con, "meta_backups")) {
      db_execute(
        con, "UPDATE meta_backups SET manifest_sha256 = ?, ledger_sha256 = ?, recipients = ?
              WHERE backup_id = ?", about$manifest_sha256, about$ledger_sha256,
        paste(sort(about$recipients, method = "radix"), collapse = ","), about$backup_id
      )
    }
    db_execute(con, "DELETE FROM app_metadata WHERE key = 'backup_failure'")
  })
}

# ---- What is on the disk ----------------------------------------------------------------

# One row for each backup, newest first. The descriptions are not encrypted and not signed, so
# they only say where to look: a restoration trusts nothing but the content of the backup.
list_backups <- function(dir) {
  files <- list.files(dir, pattern = "^superset-backup-.*[.]age$")
  names <- sub("[.]age$", "", files)
  names <- names[grepl(BACKUP_NAME, names) & is_plain_file(file.path(dir, paste0(names, ".age")))]
  rows <- lapply(names, function(name) {
    about <- tryCatch(
      jsonlite::fromJSON(file.path(dir, paste0(name, ".json"))), error = function(e) NULL,
      warning = function(w) NULL
    )
    one <- function(x, kind) length(x) == 1 && !is.na(x) && kind(x)
    sound <- is.list(about) && identical(about$format, BACKUP_FORMAT) &&
      one(about$backup_id, is.character) &&
      startsWith(sub(".*-", "", name), substr(about$backup_id, 1, 8)) &&
      one(about$created_at, is.character) && one(about$sha256, is.character) &&
      one(about$kind, is.character) && one(about$ledger_generation, is_count) &&
      one(about$bytes, is_count) &&
      identical(as.numeric(about$bytes), file.size(file.path(dir, paste0(name, ".age"))))
    data.frame(
      name = name, backup_id = if (sound) about$backup_id else NA_character_,
      kind = if (sound) about$kind else NA_character_,
      created_at = if (sound) about$created_at else NA_character_,
      sha256 = if (sound) about$sha256 else NA_character_,
      bytes = if (sound) as.numeric(about$bytes) else NA_real_,
      ledger_generation = if (sound) about$ledger_generation else NA_real_,
      recipients = if (sound) paste(about$recipients, collapse = ",") else NA_character_,
      sound = sound
    )
  })
  found <- do.call(rbind, c(rows, list(data.frame(
    name = character(), backup_id = character(), kind = character(), created_at = character(),
    sha256 = character(), bytes = numeric(), ledger_generation = numeric(),
    recipients = character(), sound = logical()
  ))))
  found[order(found$created_at, found$name, decreasing = TRUE), ]
}

find_backup <- function(dir, name) {
  found <- list_backups(dir)
  found <- found[found$name == sub("[.]age$", "", name), ]
  if (nrow(found) != 1) maintenance_abort("backup_unknown")
  if (!found$sound) maintenance_abort("backup_damaged")
  as.list(found)
}

# ---- Removal -------------------------------------------------------------------------

# Which backups may go because they are older than the retention? Never the newest one that is
# whole, never the newest one that was tested, and none that something still needs.
expired_backups <- function(con, dir, now = Sys.time()) {
  found <- list_backups(dir)
  known <- DBI::dbGetQuery(con, "SELECT backup_id, held_for FROM meta_backups")
  tested <- DBI::dbGetQuery(con, "
    SELECT backup_id FROM meta_restore_tests ORDER BY restore_test_id DESC")$backup_id
  keep <- c(
    found$backup_id[found$sound][1], tested[tested %in% found$backup_id][1],
    known$backup_id[!is.na(known$held_for)]
  )
  limit <- format(now - BACKUP_KEEP_DAYS * 86400, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
  # One that this database does not know, for example made before a restoration, is not removed
  # unless it is a routine one.
  known_or_routine <- found$backup_id %in% known$backup_id | found$kind == "routine"
  found[found$sound & found$created_at < limit & !found$backup_id %in% keep & known_or_routine, ]
}

# Which backups may still hold what was deleted or redacted? Those made before its ledger.
affected_backups <- function(con, dir) {
  newest <- db_query(con, "SELECT max(generation) AS n FROM meta_deletions")$n
  found <- list_backups(dir)
  if (is.na(newest)) {
    return(found[0, ])
  }
  # Without its description a backup does not say how old it is. The database can know it.
  known <- db_query(con, "SELECT backup_id, ledger_generation FROM meta_backups")
  for (row in which(!found$sound)) {
    same <- which(substr(known$backup_id, 1, 8) == sub(".*-", "", found$name[row]))
    file <- file.path(dir, paste0(found$name[row], ".age"))
    found$bytes[row] <- file.size(file)
    found$sha256[row] <- file_sha256(file)
    if (length(same) == 1) {
      found[row, c("backup_id", "ledger_generation")] <- known[same, ]
    }
  }
  found[is.na(found$ledger_generation) | found$ledger_generation < newest, ]
}

# `keep` is a backup that must be whole before anything is removed.
remove_backups <- function(con, dir, backups, keep) {
  if (is.null(keep) || keep$backup_id %in% backups$backup_id || !backup_intact(dir, keep)) {
    maintenance_abort("no_replacement")
  }
  for (row in seq_len(nrow(backups))) {
    unlink(file.path(dir, paste0(backups$name[row], c(".age", ".json"))))
    ingest_transaction(con, function() {
      db_execute(
        con, "UPDATE meta_backups SET removed_at = ?, held_for = NULL WHERE backup_id = ?",
        utc_now(), backups$backup_id[row]
      )
    })
  }
  sync_to_disk(dir)
  gone <- !file.exists(file.path(dir, paste0(backups$name, ".age")))
  if (!all(gone) || !backup_intact(dir, keep)) maintenance_abort("verification_failed")
  sum(gone)
}

backup_intact <- function(dir, about) {
  file <- file.path(dir, paste0(about$name, ".age"))
  is_plain_file(file) && file.size(file) == about$bytes && file_sha256(file) == about$sha256
}

# ---- Status --------------------------------------------------------------------------

# Nothing here runs by itself, so "overdue" is how it looks when nobody has made a backup.
backup_status <- function(con, now = Sys.time()) {
  last <- as.list(DBI::dbGetQuery(con, "
    SELECT created_at, kind, bytes, seconds, ledger_generation FROM meta_backups
    WHERE removed_at IS NULL ORDER BY created_at DESC LIMIT 1"))
  tests <- DBI::dbGetQuery(con, "
    SELECT recipient, max(tested_at) AS tested_at FROM meta_restore_tests GROUP BY recipient")
  age <- function(time) {
    as.numeric(now) - as.numeric(as.POSIXct(time, "UTC", format = "%Y-%m-%dT%H:%M:%SZ"))
  }
  made <- length(last$created_at) == 1
  newest_test <- if (nrow(tests) > 0) max(tests$tested_at) else NA_character_
  list(
    last_backup = if (made) last,
    backup_overdue = !made || age(last$created_at) > BACKUP_INTERVAL_SECONDS,
    last_failure = get_metadata(con, "backup_failure"),
    last_restore_test = newest_test,
    restore_test_overdue = is.na(newest_test) || age(newest_test) > RESTORE_TEST_DAYS * 86400,
    identities_tested = nrow(tests),
    automatic = FALSE
  )
}
