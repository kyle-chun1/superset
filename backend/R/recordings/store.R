# Saving what an original file holds: first the approved fields as a revision with its
# blocks, then the current samples and laps of the activity. Each of the two steps is one
# transaction. If the second fails, the first is kept and it can be repeated without a
# download. The current recording names the revision and the rules it was made from.

RECORDING_OPERATION <- "original_file"
# The decoder, its parser and its field table. A test compares them with the installed ones.
RECORDING_DECODER <- "superset-decoder/1, fit-file-parser 7.2.0, fields 21.171"

# Parts of a file that are left out, and that the decoder reports by these names.
UNSUPPORTED_PARTS <- c(
  "developer_fields", "heart_rate_variability", "strength_sets", "swimming_lengths",
  "timer_events"
)

load_recording_rules <- function(definitions_dir, policy = "fit/1", dictionary = "fit/1") {
  list(
    definitions_dir = definitions_dir,
    versions = list(
      privacy_policy = policy, serialization = BLOCK_ENCODING, validation = RECORDING_DECODER,
      dictionary = dictionary, normalization = RECORDING_NORMALIZATION
    ),
    policy_file = fit_policy_file(definitions_dir, policy),
    policy = load_fit_policy(definitions_dir, policy),
    dictionary = load_fit_dictionary(definitions_dir, dictionary),
    # What was found while decoding and interpreting the blocks is the whole validation.
    validate = function(payload, operation, carried, ...) {
      list(outcome = if (nrow(carried) > 0) "partial" else "valid", issues = carried)
    },
    sha256 = definitions_sha256(definitions_dir, definition_folders(policy, dictionary))
  )
}

# ---- Raw layer ----------------------------------------------------------------------

# Save the approved fields of one downloaded file that belongs to `activity_id`. The file
# itself is not touched. Returns the status (added, unchanged, repeated, suppressed or
# refused), and for "refused" a fixed reason, in which case nothing is saved.
ingest_original_file <- function(con, rules, batch_id, activity_id, file, retrieved_at,
                                 decode = run_decoder) {
  if (!is_file_id(activity_id) ||
        !identical(retrieved_at, paste0(strict_time(sub("Z$", "", retrieved_at)), "Z"))) {
    ingest_abort("invalid_argument")
  }
  prepared <- prepare_recording(
    decode(file, FILE_CHECK_DECODER_SECONDS, policy = rules$policy_file), rules
  )
  if (!is.null(prepared$refused)) {
    return(list(status = "refused", reason = prepared$refused))
  }
  save_recording_revision(con, rules, batch_id, activity_id, prepared, retrieved_at)
}

# Everything that takes time or can fail, before the database is locked.
prepare_recording <- function(decoded, rules) {
  problem <- c(decoded$error, decoded$report$error)
  if (length(problem) > 0) {
    # Only ever a fixed code, never text from a file.
    known <- is.character(problem) && grepl("^[a-z_]{1,40}$", problem[1])
    return(list(refused = if (known) problem[1] else "decoder_failed"))
  }
  recording <- decoded$report$recording
  versions <- sprintf(
    "superset-decoder/1, fit-file-parser %s, fields %s",
    decoded$report$parser_version, recording$field_table
  )
  if (!identical(versions, rules$versions$validation)) {
    ingest_abort("definition_changed")
  }
  stated <- c(recording$protocol, recording$profile)
  if (length(stated) != 2 || !all(grepl("^[0-9]{1,3}[.][0-9]{1,3}$", stated)) ||
        !setequal(names(recording$blocks), BLOCK_KINDS) || !isTRUE(recording$sessions %in% 0:1)) {
    ingest_abort("recording_invalid")
  }
  stored <- lapply(stats::setNames(nm = BLOCK_KINDS), function(kind) {
    block <- recording$blocks[[kind]]
    check_block(block, rules$policy[[kind]], "recording_invalid")
    pack_block(block_text(kind, block, rules$policy[[kind]]), block$rows)
  })
  # Read back from the compressed form, as every later use will.
  result <- interpret_recording(
    lapply(stats::setNames(nm = BLOCK_KINDS), function(kind) unpack_block(stored[[kind]], kind)),
    rules$dictionary
  )
  if (!is.null(result$problem)) {
    return(list(refused = result$problem))
  }
  payload <- canonical_json(list(
    blocks = lapply(stored, function(block) list(rows = block$rows, sha256 = block$sha256)),
    profile = recording$profile, protocol = recording$protocol, sessions = recording$sessions
  ))
  unread <- unlist(recording$unsupported)
  if (!all(unread %in% UNSUPPORTED_PARTS)) ingest_abort("recording_invalid")
  if (length(unread) > 0) result$issues <- rbind(result$issues, issue(unread, "unsupported"))
  list(
    blocks = stored,
    record = list(
      payload = payload, sha256 = sha256_text(payload), issues = result$issues,
      unlisted = as.integer(recording$unlisted_fields), updated_at = NA_character_,
      schema = paste("FIT profile", recording$field_table)
    )
  )
}

pack_block <- function(text, rows) {
  bytes <- charToRaw(text)
  if (length(bytes) > BLOCK_MAX_BYTES) ingest_abort("input_too_large")
  list(rows = rows, bytes = length(bytes), sha256 = sha256_text(text), content = gzip_bytes(bytes))
}

# A block is used only if it is exactly what was saved. The size stated beside it is not
# trusted either: never more than the fixed limit is unpacked.
unpack_block <- function(stored, kind) {
  bytes <- gunzip_bytes(stored$content, min(stored$bytes, BLOCK_MAX_BYTES))
  if (is.null(bytes) || length(bytes) != stored$bytes ||
        !identical(paste0(openssl::sha256(bytes)), stored$sha256)) {
    ingest_abort("block_damaged")
  }
  block <- parse_block(rawToChar(bytes), kind)
  if (block$rows != stored$rows) ingest_abort("block_damaged")
  block
}

save_recording_revision <- function(con, rules, batch_id, activity_id, prepared, retrieved_at) {
  ingest_transaction(con, function() {
    batch <- running_batch(con, batch_id)
    if (batch$operation != RECORDING_OPERATION) ingest_abort("invalid_argument")
    record <- c(prepared$record, list(identity_key = paste0("id:", activity_id)))
    record$known_key <- record$identity_key
    pipeline <- pipeline_version_id(con, rules)
    saved <- save_record(con, rules, pipeline, batch, record, retrieved_at)
    if (saved$status == "added") {
      for (kind in BLOCK_KINDS) {
        block <- prepared$blocks[[kind]]
        DBI::dbExecute(
          con, "INSERT INTO raw_sample_blocks VALUES (?, ?, ?, ?, ?, ?, ?)",
          params = list(
            saved$revision_id, kind, block$rows, BLOCK_ENCODING, block$bytes, block$sha256,
            list(block$content)
          )
        )
      }
    }
    db_execute(
      con, "UPDATE meta_ingestion_batches SET
              pages_committed = pages_committed + 1, records_received = records_received + 1,
              records_unchanged = records_unchanged + ?, revisions_added = revisions_added + ?,
              records_suppressed = records_suppressed + ?, unlisted_fields = unlisted_fields + ?,
              last_progress_at = ?
            WHERE batch_id = ?",
      as.integer(saved$status == "unchanged"), as.integer(saved$status == "added"),
      as.integer(saved$status == "suppressed"), record$unlisted, utc_now(), batch_id
    )
    saved[intersect(c("status", "revision_id"), names(saved))]
  })
}

# The blocks of any revision, checked. This is all that a later reconstruction needs.
read_blocks <- function(con, revision_id) {
  rows <- db_query(con, "SELECT * FROM raw_sample_blocks WHERE raw_revision_id = ?", revision_id)
  manifest <- jsonlite::fromJSON(stored_payload(con, revision_id))$blocks
  if (!setequal(rows$block_kind, BLOCK_KINDS) || !all(rows$encoding == BLOCK_ENCODING) ||
        !all(rows$content_sha256 == vapply(manifest[rows$block_kind], `[[`, "", "sha256"))) {
    ingest_abort("block_damaged")
  }
  lapply(stats::setNames(nm = BLOCK_KINDS), function(kind) {
    row <- rows[rows$block_kind == kind, ]
    unpack_block(list(
      rows = row$row_count, bytes = row$uncompressed_bytes, sha256 = row$content_sha256,
      content = row$content[[1]]
    ), kind)
  })
}

# ---- Canonical layer ----------------------------------------------------------------

# Bring the current recordings up to date, for one batch or for everything stored. Like
# normalize_all(), it can be repeated at any time, and a failure concerns one activity.
# Outcomes: created, changed, unchanged, suppressed, no_activity (it has not been read from
# the activity list or detail yet) or failed.
normalize_recordings <- function(con, rules, batch_id = NA_integer_) {
  entities <- db_query(con, "
    SELECT source_id, identity_key, raw_record_id FROM raw_records r
    WHERE operation = ? AND (? IS NULL OR EXISTS (
      SELECT 1 FROM raw_record_revisions v JOIN raw_retrievals t USING (raw_revision_id)
      WHERE v.raw_record_id = r.raw_record_id AND t.batch_id = ?))
    ORDER BY 1, 2", RECORDING_OPERATION, batch_id, batch_id)
  results <- lapply(seq_len(nrow(entities)), function(row) {
    tryCatch(
      normalize_recording(con, rules, as.list(entities[row, ])),
      ingest_error = function(e) list(outcome = "failed", reason = e$code)
    )
  })
  entities$outcome <- vapply(results, `[[`, "", "outcome")
  entities$reason <- vapply(results, function(r) c(r$reason, NA_character_)[1], "")
  entities
}

normalize_recording <- function(con, rules, entity) {
  for (attempt in seq_len(NORMALIZATION_ATTEMPTS)) {
    revision <- current_recording_revision(con, entity)
    result <- interpret_recording(read_blocks(con, revision$raw_revision_id), rules$dictionary)
    if (!is.null(result$problem)) {
      return(list(outcome = "failed", reason = result$problem))
    }
    saved <- ingest_transaction(con, function() {
      # Somebody saved another recording in between. Start again with that one.
      if (identical(current_recording_revision(con, entity), revision)) {
        save_recording(con, rules, entity, revision, result)
      }
    })
    if (!is.null(saved)) {
      return(list(outcome = saved))
    }
  }
  ingest_abort("stale_input")
}

current_recording_revision <- function(con, entity) {
  db_query(
    con, "SELECT v.raw_revision_id, json_extract(v.payload, '$.profile') AS profile,
                 p.validation AS decoder
          FROM raw_records r
          JOIN raw_record_revisions v ON v.raw_revision_id = r.current_revision_id
          JOIN meta_pipeline_versions p USING (pipeline_version_id)
          WHERE r.raw_record_id = ?", entity$raw_record_id
  )
}

# The whole recording is replaced or nothing is. Children go with their recording.
save_recording <- function(con, rules, entity, revision, result) {
  if (is_suppressed(con, entity$source_id, "activity", entity$identity_key)) {
    return("suppressed")
  }
  activity <- db_query(
    con, "SELECT a.observation_id, c.raw_revision_id, p.dictionary, p.normalization
          FROM core_observations o
          JOIN core_activities a USING (observation_id)
          LEFT JOIN core_activity_recordings c USING (observation_id)
          LEFT JOIN meta_pipeline_versions p USING (pipeline_version_id)
          WHERE o.source_id = ? AND o.domain = 'activity' AND o.identity_key = ?",
    entity$source_id, entity$identity_key
  )
  if (nrow(activity) == 0) {
    return("no_activity")
  }
  if (activity$raw_revision_id %in% revision$raw_revision_id &&
        activity$dictionary == rules$versions$dictionary &&
        activity$normalization == rules$versions$normalization) {
    return("unchanged")
  }
  id <- activity$observation_id
  counts <- c(length(result$samples[[1]]), length(result$laps[[1]]))
  db_execute(con, "DELETE FROM core_activity_recordings WHERE observation_id = ?", id)
  db_execute(
    con, "INSERT INTO core_activity_recordings VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
    id, revision$raw_revision_id, pipeline_version_id(con, rules), result$time_base_utc,
    result$time_resolution_ms, counts[1], counts[2], revision$decoder, revision$profile
  )
  insert_rows(con, "core_activity_samples", "sample_sequence", id, result$samples)
  insert_rows(con, "core_activity_laps", "lap_sequence", id, result$laps)
  if (is.na(activity$raw_revision_id)) "created" else "changed"
}

# Table and column names come from the dictionary and this file, never from data.
insert_rows <- function(con, table, sequence, observation_id, columns) {
  n <- length(columns[[1]])
  if (n == 0) {
    return(invisible())
  }
  # The database would store NaN as NULL without a word.
  usable <- vapply(columns, function(x) {
    length(x) == n && !any(is.nan(x) | is.infinite(x))
  }, TRUE)
  if (!all(usable)) ingest_abort("unsupported_value")
  sql <- sprintf(
    "INSERT INTO %s (observation_id, %s, %s) VALUES (?, ?%s)",
    table, sequence, paste(names(columns), collapse = ", "), strrep(", ?", length(columns))
  )
  DBI::dbExecute(con, sql, params = c(list(rep(observation_id, n), seq_len(n)), unname(columns)))
  invisible()
}
