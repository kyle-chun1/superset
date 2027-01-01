# Permanent deletion of single observations. The order of the steps makes it safe to stop at any
# point, and resume_privacy() goes on from there:
#
# 1. One transaction notes the intent, the keys that may not come back, and a new ledger state.
# 2. The ledger goes to the backup disk.
# 3. One transaction deletes.
# 4. A check that nothing is left, and only then it counts as completed.
# 5. Freed pages and the WAL file are cleaned.

# Everything that can depend on an observation, in the order of deletion. Each table is named, so
# nothing disappears through a cascade that nobody thought of. A test compares this with the
# schema. `?1` is the observation.
OBSERVATION_TABLES <- c(
  core_recording_checks = "observation_version_id IN
    (SELECT observation_version_id FROM core_observation_versions WHERE observation_id = ?1)",
  core_activity_laps = "observation_id = ?1",
  core_activity_samples = "observation_id = ?1",
  core_activity_recordings = "observation_id = ?1",
  core_running_activities = "observation_id = ?1",
  core_activities = "observation_id = ?1",
  core_daily_health = "observation_id = ?1",
  core_sleep_sessions = "observation_id = ?1",
  core_body_measurements = "observation_id = ?1",
  core_measurement_status = "observation_id = ?1",
  core_observation_lineage = "observation_version_id IN
    (SELECT observation_version_id FROM core_observation_versions WHERE observation_id = ?1)",
  core_observation_versions = "observation_id = ?1",
  core_observations = "observation_id = ?1"
)
# `?1` is the raw record.
OF_RECORD <- "raw_revision_id IN
    (SELECT raw_revision_id FROM raw_record_revisions WHERE raw_record_id = ?1)"
RECORD_TABLES <- c(
  sync_absence_checks = "raw_record_id = ?1",
  core_recording_checks = OF_RECORD,
  raw_validation_issues = paste(
    "raw_validation_id IN (SELECT raw_validation_id FROM raw_validations WHERE", OF_RECORD, ")"
  ),
  raw_validations = OF_RECORD,
  raw_retrievals = OF_RECORD,
  raw_sample_blocks = OF_RECORD,
  meta_redacted_revisions = OF_RECORD,
  raw_record_revisions = "raw_record_id = ?1",
  raw_records = "raw_record_id = ?1"
)

# For derived results, which come with M5. Each function gets the connection and the observation
# ids, runs inside the transaction of step 3, and must remove or invalidate what was computed
# from them. There are none yet.
DERIVED_RESULTS <- list()

# ---- Scope ------------------------------------------------------------------------------

# One line for each observation: its domain and its key, such as "activity id:123".
read_deletion_list <- function(path, source_root) {
  problem <- private_file_problem(path, source_root, 1024^2)
  if (!is.null(problem)) maintenance_abort("identity_unsafe")
  lines <- trimws(readLines(path, warn = FALSE))
  lines <- unique(lines[nzchar(lines)])
  parts <- strsplit(lines, " +")
  domains <- unique(vapply(RAW_OPERATIONS, `[[`, "", "domain"))
  sound <- vapply(parts, function(part) {
    length(part) == 2 && part[1] %in% domains && grepl("^(id|date|time):[0-9-]+$", part[2])
  }, TRUE)
  if (length(lines) == 0 || !all(sound)) maintenance_abort("nothing_selected")
  data.frame(
    domain = vapply(parts, `[`, "", 1), identity_key = vapply(parts, `[`, "", 2)
  )
}

# What belongs to one key. A record with a contradiction has no key of its own, but its content
# still names the activity.
entity_scope <- function(con, source_id, domain, key) {
  records <- db_query(
    con, "SELECT raw_record_id FROM raw_records
          WHERE source_id = ? AND domain = ? AND identity_key = ?", source_id, domain, key
  )$raw_record_id
  unresolved <- db_query(
    con, "SELECT r.raw_record_id, r.operation, v.payload
          FROM raw_records r JOIN raw_record_revisions v USING (raw_record_id)
          WHERE r.source_id = ? AND r.domain = ? AND r.identity_key LIKE 'unresolved:%'
            AND r.operation <> 'original_file'", source_id, domain
  )
  same <- vapply(seq_len(nrow(unresolved)), function(row) {
    identical(
      record_identity(parse_source_json(unresolved$payload[row]), unresolved$operation[row]), key
    )
  }, TRUE)
  list(
    observations = db_query(
      con, "SELECT observation_id FROM core_observations
            WHERE source_id = ? AND domain = ? AND identity_key = ?", source_id, domain, key
    )$observation_id,
    records = sort(unique(c(records, unresolved$raw_record_id[same])))
  )
}

preview_deletion <- function(con, items, source_key = "garmin") {
  source_id <- db_query(
    con, "SELECT source_id FROM meta_sources WHERE source_key = ?", source_key
  )$source_id
  if (length(source_id) != 1) maintenance_abort("nothing_selected")
  scopes <- lapply(seq_len(nrow(items)), function(row) {
    scope <- entity_scope(con, source_id, items$domain[row], items$identity_key[row])
    scope$stored <- length(c(scope$observations, scope$records)) > 0
    scope$known <- is_suppressed(con, source_id, items$domain[row], items$identity_key[row])
    scope
  })
  stored <- vapply(scopes, `[[`, TRUE, "stored")
  # A key that is not there is probably a mistake. One that was deleted before is no problem.
  if (!all(stored | vapply(scopes, `[[`, TRUE, "known")) || !any(stored)) {
    maintenance_abort("nothing_selected")
  }
  observations <- unlist(lapply(scopes, `[[`, "observations"))
  records <- unlist(lapply(scopes, `[[`, "records"))
  revisions <- rows_for(con, records, "
    SELECT raw_revision_id, payload_sha256 FROM raw_record_revisions WHERE raw_record_id = ?")
  versions <- rows_for(con, observations, "
    SELECT observation_version_id, snapshot_sha256 FROM core_observation_versions
    WHERE observation_id = ?")
  recordings <- rows_for(con, observations, "
    SELECT sample_count FROM core_activity_recordings WHERE observation_id = ?")
  preview <- list(
    kind = "deletion", items = items[stored, ], source_id = source_id,
    counts = list(
      observations = length(observations), versions = nrow(versions), records = length(records),
      revisions = nrow(revisions), recordings = nrow(recordings),
      samples = sum(recordings$sample_count)
    )
  )
  with_confirmation(con, preview, list(items[stored, ], revisions, versions))
}

rows_for <- function(con, ids, query) {
  found <- lapply(ids, function(id) db_query(con, query, id))
  if (length(found) == 0) db_query(con, query, -1L) else do.call(rbind, found)
}

# The text that the owner repeats to confirm. It stands for exactly this scope, this database and
# this state of the ledger, so it is of no use for anything else.
with_confirmation <- function(con, preview, scope) {
  state <- list(
    preview$kind, scope, preview$counts, database_instance(con),
    db_query(con, "SELECT coalesce(max(generation), 0) AS n FROM meta_ledger_generations")$n
  )
  preview$confirmation <- substr(
    sha256_text(as.character(jsonlite::toJSON(state, digits = NA))), 1, 12
  )
  preview
}

require_confirmation <- function(preview, confirmation) {
  if (!identical(tolower(trimws(confirmation)), preview$confirmation)) {
    maintenance_abort("confirmation_differs")
  }
}

# ---- Execution ---------------------------------------------------------------------------

delete_items <- function(con, config, backup, source_root, rules, items, confirmation) {
  preview <- preview_deletion(con, items)
  require_confirmation(preview, confirmation)
  dir <- prepare_privacy_operation(con, config, backup, source_root)
  ingest_transaction(con, function() {
    id <- begin_privacy_operation(con, "owner_request")
    for (row in seq_len(nrow(preview$items))) {
      db_execute(
        con, "INSERT INTO meta_deletion_suppressions (source_id, domain, identity_key, deletion_id)
              VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING",
        preview$source_id, preview$items$domain[row], preview$items$identity_key[row], id
      )
      # Stored again in spite of an earlier deletion: that row moves to this one.
      db_execute(
        con, "UPDATE meta_deletion_suppressions SET deletion_id = ?
              WHERE source_id = ? AND domain = ? AND identity_key = ?",
        id, preview$source_id, preview$items$domain[row], preview$items$identity_key[row]
      )
    }
    announce_directives(con)
  })
  c(preview["counts"], finish_privacy_operations(con, config, backup, dir, rules))
}

# Everything that can go wrong outside the database is tried before anything is noted.
prepare_privacy_operation <- function(con, config, backup, source_root) {
  if (nrow(open_deletions(con)) > 0) maintenance_abort("privacy_pending")
  dir <- open_destination(con, config, backup, source_root)
  check_recipients(con, backup, dir)
  require_space(dir, LEDGER_MAX_BYTES)
  require_space(dirname(config$db_path), 0)
  clean_partial_files(dir)
  # One that was interrupted before it was noted is replaced by what the owner asks for now.
  settle_anchor(con, dir, abandon = TRUE)
  renew_ledger(con, dir, backup)
  dir
}

# Inside a transaction. From its end on, no synchronization, backup or other operation begins
# before this one is finished.
begin_privacy_operation <- function(con, cause) {
  id <- random_id()
  db_execute(
    con, "INSERT INTO meta_deletions (deletion_id, cause, requested_at, generation)
          VALUES (?, ?, ?, ?)", id, cause, utc_now(), add_ledger_generation(con)
  )
  id
}

# Also the way to go on after an interruption.
resume_privacy <- function(con, config, backup, source_root, rules) {
  dir <- open_destination(con, config, backup, source_root)
  check_recipients(con, backup, dir)
  clean_partial_files(dir)
  forgotten <- settle_anchor(con, dir, abandon = TRUE)
  c(finish_privacy_operations(con, config, backup, dir, rules), list(never_begun = forgotten))
}

finish_privacy_operations <- function(con, config, backup, dir, rules) {
  publish_ledger(con, dir, backup)
  open <- open_deletions(con)
  for (id in open$deletion_id) {
    apply_directive(con, rules, id)
    complete_directive(con, rules, id)
  }
  uncleaned <- db_query(con, "SELECT count(*) AS n FROM meta_deletions
                              WHERE completed_at IS NOT NULL AND cleanup IS NOT 'complete'")$n
  list(finished = nrow(open), cleanup = if (uncleaned > 0) clean_storage(con) else "complete")
}

# Steps 3 and 4 for a deletion or redaction. Repeating it changes nothing. Used for a restored
# database too.
apply_directive <- function(con, rules, id) {
  ingest_transaction(con, function() {
    allow_history_change(con, id, function() {
      items <- directive_items(con, id)
      for (row in seq_len(nrow(items))) delete_entity(con, as.list(items[row, ]))
      fields <- directive_fields(con, id)
      if (nrow(fields) > 0) redact_fields(con, rules, id, fields)
    })
  })
}

complete_directive <- function(con, rules, id) {
  ingest_transaction(con, function() {
    if (!directive_fulfilled(con, rules, id)) maintenance_abort("privacy_failed")
    db_execute(
      con, "UPDATE meta_deletions SET completed_at = ? WHERE deletion_id = ?", utc_now(), id
    )
  })
}

# The only way to change history. See meta_history_exception in migration 0006.
allow_history_change <- function(con, id, fn) {
  db_execute(con, "INSERT INTO meta_history_exception (deletion_id) VALUES (?)", id)
  fn()
  db_execute(con, "DELETE FROM meta_history_exception")
}

directive_items <- function(con, id) {
  db_query(con, "SELECT source_id, domain, identity_key FROM meta_deletion_suppressions
                 WHERE deletion_id = ? ORDER BY 1, 2, 3", id)
}

directive_fields <- function(con, id) {
  db_query(con, "SELECT operation, field_path FROM meta_redactions
                 WHERE deletion_id = ? ORDER BY 1, 2", id)
}

delete_entity <- function(con, item) {
  scope <- entity_scope(con, item$source_id, item$domain, item$identity_key)
  for (invalidate in DERIVED_RESULTS) invalidate(con, scope$observations)
  forget_coverage_counts(con, scope$records)
  # The pointers to the current rows first, which the constraints would protect.
  for (id in scope$observations) {
    db_execute(
      con, "UPDATE core_observations SET current_version_id = NULL WHERE observation_id = ?", id
    )
    delete_from(con, OBSERVATION_TABLES, id)
  }
  for (id in scope$records) {
    db_execute(
      con, "UPDATE raw_records SET current_revision_id = NULL WHERE raw_record_id = ?", id
    )
    delete_from(con, RECORD_TABLES, id)
  }
  # Also finished items, because they hold the key. Requests keep their counts and lose the link.
  for (operation in domain_operations(item$domain)) {
    db_execute(
      con, "DELETE FROM sync_work WHERE source_id = ? AND operation = ? AND identity_key = ?",
      item$source_id, operation, item$identity_key
    )
  }
}

delete_from <- function(con, tables, id) {
  # Names and conditions from this file, never data.
  for (table in names(tables)) {
    db_execute(con, sprintf("DELETE FROM %s WHERE %s", table, tables[[table]]), id)
  }
}

domain_operations <- function(domain) {
  known <- vapply(c(names(RAW_OPERATIONS), RECORDING_OPERATION), operation_domain, "")
  names(known)[known == domain]
}

# How many records a day had is a trace of a deleted one. That the day was read stays.
forget_coverage_counts <- function(con, records) {
  for (operation in names(DAY_PATHS)) {
    for (id in records) {
      db_execute(
        con, "UPDATE sync_coverage SET records = NULL
              WHERE operation = ?1 AND (source_id, local_date) IN (
                SELECT r.source_id, substr(json_extract(v.payload, ?2), 1, 10)
                FROM raw_records r JOIN raw_record_revisions v USING (raw_record_id)
                WHERE r.raw_record_id = ?3 AND r.operation = ?1)",
        operation, DAY_PATHS[[operation]], id
      )
    }
  }
}

# Is nothing left of what this deletion or redaction names?
directive_fulfilled <- function(con, rules, id) {
  items <- directive_items(con, id)
  gone <- vapply(seq_len(nrow(items)), function(row) {
    item <- as.list(items[row, ])
    scope <- entity_scope(con, item$source_id, item$domain, item$identity_key)
    work <- db_query(
      con, "SELECT operation FROM sync_work WHERE source_id = ? AND identity_key = ?",
      item$source_id, item$identity_key
    )$operation
    length(unlist(scope)) == 0 && !any(work %in% domain_operations(item$domain))
  }, TRUE)
  fields <- directive_fields(con, id)
  all(gone) && (nrow(fields) == 0 || fields_removed(con, rules, fields))
}

# ---- Cleaning --------------------------------------------------------------------------

# Pages that were freed are overwritten already (secure_delete). This removes them, and empties
# the WAL file, which holds older pages. What the disk itself keeps is out of reach.
# It is done after every deletion and redaction. If there is no space for the copy that
# SQLite makes, or a reader is in the way, the result says so and --resume tries again.
clean_storage <- function(con) {
  path <- database_file(con)
  done <- tryCatch(
    {
      # A prepared restoration is an older state in plain text. After this change it is not possible
      # to activate it anyway.
      unlink(restore_folder(path), recursive = TRUE)
      if (dir.exists(restore_folder(path))) maintenance_abort("tool_failed")
      if (free_bytes(dirname(path)) < 2 * database_bytes(con) + SPACE_RESERVE) {
        maintenance_abort("space_low")
      }
      DBI::dbExecute(con, "VACUUM")
      checkpoint <- DBI::dbGetQuery(con, "PRAGMA wal_checkpoint(TRUNCATE)")
      checkpoint$busy == 0
    },
    error = function(e) FALSE
  )
  result <- if (isTRUE(done)) "complete" else "incomplete"
  ingest_transaction(con, function() {
    db_execute(
      con, "UPDATE meta_deletions SET cleanup = ? WHERE completed_at IS NOT NULL
              AND cleanup IS NOT 'complete'", result
    )
  })
  result
}

database_file <- function(con) {
  found <- DBI::dbGetQuery(con, "PRAGMA database_list")
  found$file[found$name == "main"]
}
