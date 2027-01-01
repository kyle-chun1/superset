# The deletion ledger: what the owner has deleted or removed from history, so that no restoration
# brings it back. The database has it, and the backup disk has an encrypted copy of every state,
# called a generation. Each generation is complete, so only the newest one is needed.
#
# A file cannot prove that it is the newest, and anybody with the public keys can encrypt one. So
# the database, the file of R/maintenance/anchor.R beside it, the descriptions and contents of the
# backups, and the receipt that the owner keeps say which one must be there.

LEDGER_FORMAT <- "superset-ledger/1"
LEDGER_NAME <- "^superset-ledger-[0-9]{8}[.]age$"
LEDGER_MAX_BYTES <- 64 * 1024^2

ledger_name <- function(generation) sprintf("superset-ledger-%08d", as.integer(generation))
ledger_file <- function(dir, generation) file.path(dir, paste0(ledger_name(generation), ".age"))

# The newest generation that is safely outside, or 0.
ledger_head <- function(con) {
  none <- list(generation = 0L, sha256 = NA_character_)
  if (!DBI::dbExistsTable(con, "meta_ledger_generations")) {
    return(none)
  }
  row <- db_query(con, "
    SELECT generation, sha256, recipients FROM meta_ledger_generations
    WHERE published_at IS NOT NULL ORDER BY generation DESC LIMIT 1")
  if (nrow(row) == 1) as.list(row) else none
}

open_deletions <- function(con) {
  db_query(con, "
    SELECT deletion_id, cause, generation FROM meta_deletions
    WHERE completed_at IS NULL ORDER BY generation, requested_at, deletion_id")
}

# Call inside a transaction. The file follows with publish_ledger().
add_ledger_generation <- function(con) {
  db_query(con, "
    INSERT INTO meta_ledger_generations (generation, created_at)
    SELECT coalesce(max(generation), 0) + 1, ? FROM meta_ledger_generations
    RETURNING generation", utc_now())$generation
}

# Make sure that the newest state is outside, readable for the present keys. A lost or damaged
# file is replaced by a new generation, because the database has everything.
renew_ledger <- function(con, dir, backup) {
  # Never write a list that somebody has changed in the database: it would look like the newest.
  settle_anchor(con, dir)
  known <- db_query(con, "SELECT coalesce(max(generation), 0) AS n FROM meta_ledger_generations")$n
  if (max(0, ledger_files(dir)) > known) maintenance_abort("ledger_inconsistent")
  publish_ledger(con, dir, backup)
  head <- ledger_head(con)
  sound <- head$generation > 0 && ledger_file_intact(dir, head$generation, head$sha256) &&
    identical(head$recipients, recipients_text(backup))
  if (!sound) {
    ingest_transaction(con, function() {
      add_ledger_generation(con)
      announce_directives(con)
    })
    settle_anchor(con, dir)
    publish_ledger(con, dir, backup)
  }
  ledger_head(con)
}

recipients_text <- function(backup) {
  paste(sort(recipient_id_all(backup$recipients), method = "radix"), collapse = ",")
}

# Write the generation that is not outside yet. This can be repeated after any interruption: the
# hash is in the database before the file gets its name, so a finished file is recognized.
publish_ledger <- function(con, dir, backup) {
  waiting <- db_query(con, "
    SELECT generation, sha256 FROM meta_ledger_generations
    WHERE published_at IS NULL ORDER BY generation")
  for (row in seq_len(nrow(waiting))) {
    generation <- waiting$generation[row]
    if (file.exists(ledger_file(dir, generation))) {
      if (!ledger_file_intact(dir, generation, waiting$sha256[row])) {
        maintenance_abort("ledger_inconsistent")
      }
    } else {
      text <- ledger_text(con, dir, generation)
      publish_encrypted(
        dir, ledger_name(generation), backup$recipients, nchar(text, "bytes"),
        function(out) writeBin(charToRaw(text), out),
        before = function(sent) {
          ingest_transaction(con, function() {
            db_execute(
              con, "UPDATE meta_ledger_generations SET sha256 = ?, recipients = ?
                    WHERE generation = ?", sent$sha256, recipients_text(backup), generation
            )
          })
          announce_ledger(con, generation, sent$sha256)
          NULL
        }
      )
    }
    ingest_transaction(con, function() {
      db_execute(
        con, "UPDATE meta_ledger_generations SET published_at = ? WHERE generation = ?",
        utc_now(), generation
      )
    })
    settle_anchor(con, dir)
  }
}

ledger_file_intact <- function(dir, generation, sha256) {
  file <- ledger_file(dir, generation)
  !is.na(sha256) && is_plain_file(file) && identical(file_sha256(file), sha256)
}

ledger_files <- function(dir) {
  files <- list.files(dir, pattern = LEDGER_NAME)
  files <- files[is_plain_file(file.path(dir, files))]
  as.integer(substr(files, 17, 24))
}

# Keys and paths only: no value, no name and no text from a provider.
ledger_text <- function(con, dir, generation) {
  # A row that refers to nothing would be left out, or make a ledger that no restoration accepts.
  for (table in c("meta_deletions", "meta_deletion_suppressions", "meta_redactions")) {
    broken <- DBI::dbGetQuery(con, sprintf("PRAGMA foreign_key_check(%s)", table))
    if (nrow(broken) > 0) maintenance_abort("ledger_incomplete")
  }
  earlier <- db_query(
    con, "SELECT generation, sha256 FROM meta_ledger_generations
          WHERE published_at IS NOT NULL AND generation < ? ORDER BY generation", generation
  )
  there <- vapply(seq_len(nrow(earlier)), function(row) {
    ledger_file_intact(dir, earlier$generation[row], earlier$sha256[row])
  }, TRUE)
  rows <- function(sql) db_query(con, sql)
  text <- as.character(jsonlite::toJSON(list(
    format = jsonlite::unbox(LEDGER_FORMAT), generation = jsonlite::unbox(generation),
    created_at = jsonlite::unbox(utc_now()), earlier = earlier[there, ],
    deletions = rows("SELECT deletion_id, cause, requested_at, generation FROM meta_deletions
                      ORDER BY generation, deletion_id"),
    suppressions = rows("
      SELECT source_key, domain, identity_key, deletion_id FROM meta_deletion_suppressions
      JOIN meta_sources USING (source_id) ORDER BY 1, 2, 3"),
    redactions = rows("SELECT deletion_id, operation, field_path, privacy_policy
                       FROM meta_redactions ORDER BY 1, 2, 3")
  ), dataframe = "rows", digits = NA))
  # What is written has to be what a restoration reads.
  if (!is_ledger(jsonlite::fromJSON(text), generation)) maintenance_abort("ledger_incomplete")
  text
}

# The newest ledger, for a restoration. `evidence` are all generations that something else speaks
# of. Anything unclear stops the restoration.
read_newest_ledger <- function(dir, identity, evidence) {
  present <- ledger_files(dir)
  # The backup before the first upgrade is older than any ledger. Nothing was deleted then, if
  # everything agrees on it: the database or the owner, and each backup on the disk.
  if (length(present) == 0 && !anyNA(evidence) && all(evidence == 0)) {
    return(list(generation = 0L, sha256 = NA_character_))
  }
  if (length(present) == 0 || max(present) < max(0, evidence, na.rm = TRUE)) {
    maintenance_abort("ledger_missing")
  }
  newest <- max(present)
  file <- ledger_file(dir, newest)
  if (file.size(file) > LEDGER_MAX_BYTES) maintenance_abort("ledger_inconsistent")
  text <- decrypt_stream(identity, file, function(input) {
    parts <- list()
    repeat {
      part <- readBin(input, "raw", STREAM_BYTES)
      if (length(part) == 0) break
      parts[[length(parts) + 1]] <- part
    }
    rawToChar(do.call(c, parts))
  })
  ledger <- tryCatch(jsonlite::fromJSON(text), error = function(e) NULL)
  if (!is_ledger(ledger, newest)) maintenance_abort("ledger_inconsistent")
  earlier <- ledger$earlier
  # An older file that is gone takes nothing with it, because the newest one is complete. One that
  # is there and differs means that somebody has changed the folder.
  intact <- vapply(seq_along(earlier$generation), function(row) {
    !earlier$generation[row] %in% present ||
      ledger_file_intact(dir, earlier$generation[row], earlier$sha256[row])
  }, TRUE)
  if (!all(intact)) maintenance_abort("ledger_inconsistent")
  ledger$sha256 <- file_sha256(file)
  ledger
}

is_ledger <- function(ledger, generation) {
  has <- function(part, columns) {
    length(ledger[[part]]) == 0 ||
      (is.data.frame(ledger[[part]]) && all(columns %in% names(ledger[[part]])))
  }
  is.list(ledger) && identical(ledger$format, LEDGER_FORMAT) &&
    isTRUE(ledger$generation == generation) && has("earlier", c("generation", "sha256")) &&
    has("deletions", c("deletion_id", "cause", "requested_at", "generation")) &&
    has("suppressions", c("source_key", "domain", "identity_key", "deletion_id")) &&
    has("redactions", c("deletion_id", "operation", "field_path", "privacy_policy")) &&
    all(ledger$suppressions$deletion_id %in% ledger$deletions$deletion_id) &&
    all(ledger$redactions$deletion_id %in% ledger$deletions$deletion_id)
}
