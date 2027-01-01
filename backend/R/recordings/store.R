# Saving what an original file holds: first the approved fields as a revision with its
# blocks, then the current samples and laps of the activity. Each of the two steps is one
# transaction. If the second fails, the first is kept and it can be repeated without a
# download. The current recording names the revision and the rules it was made from.
#
# The second step is only taken if the file belongs to the activity (see identity.R).

RECORDING_OPERATION <- "original_file"
# The decoder, its parser and its field table. A test compares them with the installed ones.
RECORDING_DECODER <- "superset-decoder/1, fit-file-parser 7.2.0, fields 21.171"

# Parts of a file that are left out, and that the decoder reports by these names.
UNSUPPORTED_PARTS <- c(
  "developer_fields", "heart_rate_variability", "strength_sets", "swimming_lengths",
  "timer_events"
)

# Why a download was not decoded. Everything else becomes decoder_failed, so that no other
# word can get through. A test compares the list with the decoder.
DECODER_REFUSALS <- c(
  "archive_encrypted", "archive_malformed", "archive_unsupported", "decoder_unavailable",
  "download_too_large", "duplicate_entry", "empty_recording", "entry_too_large", "fit_checksum",
  "fit_malformed", "fit_truncated", "isolation_unavailable", "link_or_special_file",
  "memory_limit", "nested_archive",
  "no_recording", "not_an_activity", "output_limit", "several_recordings", "several_sessions",
  "size_mismatch", "timeout", "too_many_entries", "too_many_rows", "unpacked_too_large",
  "unsafe_path"
)
# A file has some dozens of unlisted fields. A larger number says that something is wrong.
MAX_UNLISTED_FIELDS <- 10000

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
    identity = load_identity_rules(definitions_dir),
    sha256 = definitions_sha256(definitions_dir, definition_folders(policy, dictionary))
  )
}

# ---- Raw layer ----------------------------------------------------------------------

# Save the approved fields of one downloaded file that belongs to `activity_id`. The file
# itself is not touched. Returns the status (added, unchanged, repeated, suppressed or
# refused), and for "refused" a fixed reason, in which case nothing is saved.
ingest_original_file <- function(con, rules, batch_id, activity_id, file, retrieved_at,
                                 decode = run_decoder, seconds = FILE_CHECK_DECODER_SECONDS,
                                 then = NULL) {
  if (!is_file_id(activity_id) ||
        !identical(retrieved_at, paste0(strict_time(sub("Z$", "", retrieved_at)), "Z"))) {
    ingest_abort("invalid_argument")
  }
  prepared <- prepare_recording(
    decode(file, seconds, policy = rules$policy_file), rules
  )
  if (!is.null(prepared$refused)) {
    return(list(status = "refused", reason = prepared$refused))
  }
  save_recording_revision(con, rules, batch_id, activity_id, prepared, retrieved_at, then)
}

# Everything that takes time or can fail, before the database is locked.
prepare_recording <- function(decoded, rules) {
  report <- decoded$report
  if (!is.null(report) && !is.list(report)) ingest_abort("recording_invalid")
  problem <- c(decoded$error, report$error)
  if (length(problem) > 0) {
    known <- is.character(problem) && problem[1] %in% DECODER_REFUSALS
    return(list(refused = if (known) problem[1] else "decoder_failed"))
  }
  recording <- report$recording
  if (!is_recording(recording)) ingest_abort("recording_invalid")
  versions <- sprintf(
    "superset-decoder/1, fit-file-parser %s, fields %s",
    report$parser_version, recording$field_table
  )
  if (!identical(versions, rules$versions$validation)) {
    ingest_abort("definition_changed")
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
  unsupported <- sort(as.character(unlist(recording$unsupported)), method = "radix")
  payload <- canonical_json(list(
    blocks = lapply(stored, function(block) list(rows = block$rows, sha256 = block$sha256)),
    profile = recording$profile, protocol = recording$protocol, sessions = recording$sessions,
    unsupported = as.list(unsupported)
  ))
  list(
    blocks = stored,
    record = list(
      payload = payload, sha256 = sha256_text(payload),
      issues = with_unsupported(result$issues, unsupported),
      unlisted = as.integer(recording$unlisted_fields), updated_at = NA_character_,
      schema = paste("FIT profile", recording$field_table)
    )
  )
}

is_recording <- function(x) {
  is_version <- function(v) {
    is.character(v) && length(v) == 1 && grepl("^[0-9]{1,3}[.][0-9]{1,3}$", v)
  }
  if (!is.list(x)) {
    return(FALSE)
  }
  unsupported <- unlist(x$unsupported)
  is_version(x$protocol) && is_version(x$profile) &&
    is_count(x$sessions) && x$sessions <= 1 &&
    is_count(x$unlisted_fields) && x$unlisted_fields <= MAX_UNLISTED_FIELDS &&
    all(unsupported %in% UNSUPPORTED_PARTS) && !anyDuplicated(unsupported) &&
    is.list(x$blocks) && setequal(names(x$blocks), BLOCK_KINDS) && length(x$blocks) == 3
}

# What was left out belongs to the problems of a recording too.
with_unsupported <- function(issues, unsupported) {
  if (length(unsupported) == 0) issues else rbind(issues, issue(unsupported, "unsupported"))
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

# `then(status)` runs in the same transaction, as in ingest_page().
save_recording_revision <- function(con, rules, batch_id, activity_id, prepared, retrieved_at,
                                    then = NULL) {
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
    if (!is.null(then)) then(saved$status)
    saved[intersect(c("status", "revision_id"), names(saved))]
  })
}

# What a revision says about its file, checked: its versions and the hash of each block.
read_manifest <- function(con, revision_id) {
  row <- db_query(
    con, "SELECT payload, payload_sha256 FROM raw_record_revisions WHERE raw_revision_id = ?",
    revision_id
  )
  if (!identical(sha256_text(row$payload), row$payload_sha256)) ingest_abort("block_damaged")
  manifest <- tryCatch(jsonlite::parse_json(row$payload), error = function(e) NULL)
  is_entry <- function(x) {
    is.list(x) && is_count(x$rows) && is.character(x$sha256) && length(x$sha256) == 1
  }
  sound <- is.list(manifest) && is.list(manifest$blocks) &&
    setequal(names(manifest$blocks), BLOCK_KINDS) && all(vapply(manifest$blocks, is_entry, TRUE)) &&
    is.character(manifest$profile) && all(unlist(manifest$unsupported) %in% UNSUPPORTED_PARTS)
  if (!sound) ingest_abort("block_damaged")
  manifest
}

# The blocks of any revision, checked. This is all that a later reconstruction needs.
read_blocks <- function(con, revision_id, manifest = read_manifest(con, revision_id)) {
  rows <- db_query(con, "SELECT * FROM raw_sample_blocks WHERE raw_revision_id = ?", revision_id)
  if (!setequal(rows$block_kind, BLOCK_KINDS) || !all(rows$encoding == BLOCK_ENCODING) ||
        !all(rows$content_sha256 == vapply(manifest$blocks[rows$block_kind], `[[`, "", "sha256"))) {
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
# the activity list or detail yet), withheld (the reason is the result of the identity check)
# or failed.
normalize_recordings <- function(con, rules, batch_id = NA_integer_) {
  normalize_recording_entities(con, rules, db_query(con, "
    SELECT source_id, identity_key, raw_record_id FROM raw_records r
    WHERE operation = ? AND (? IS NULL OR EXISTS (
      SELECT 1 FROM raw_record_revisions v JOIN raw_retrievals t USING (raw_revision_id)
      WHERE v.raw_record_id = r.raw_record_id AND t.batch_id = ?))
    ORDER BY 1, 2", RECORDING_OPERATION, batch_id, batch_id))
}

normalize_recording_entities <- function(con, rules, entities) {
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
    if (nrow(revision) == 0) ingest_abort("stale_input") # deleted in between
    manifest <- read_manifest(con, revision$raw_revision_id)
    blocks <- read_blocks(con, revision$raw_revision_id, manifest)
    result <- interpret_recording(blocks, rules$dictionary)
    if (!is.null(result$problem)) {
      return(list(outcome = "failed", reason = result$problem))
    }
    result$issues <- with_unsupported(result$issues, unlist(manifest$unsupported))
    result$profile <- manifest$profile
    result$evidence <- recording_evidence(blocks)
    saved <- ingest_transaction(con, function() {
      # Somebody saved another recording in between. Start again with that one.
      if (identical(current_recording_revision(con, entity), revision)) {
        save_recording(con, rules, entity, revision, result)
      }
    })
    if (!is.null(saved)) {
      return(if (is.list(saved)) saved else list(outcome = saved))
    }
  }
  ingest_abort("stale_input")
}

current_recording_revision <- function(con, entity) {
  db_query(
    con, "SELECT v.raw_revision_id, p.privacy_policy, p.serialization, p.validation,
                 p.dictionary, p.definitions_sha256
          FROM raw_records r
          JOIN raw_record_revisions v ON v.raw_revision_id = r.current_revision_id
          JOIN meta_pipeline_versions p USING (pipeline_version_id)
          WHERE r.raw_record_id = ?", entity$raw_record_id
  )
}

# The rules that a recording rests on: those its blocks were read with, and the present ones
# for their interpretation.
interpretation_rules <- function(rules, revision) {
  read_with <- c("privacy_policy", "serialization", "validation")
  if (revision$privacy_policy != rules$versions$privacy_policy) {
    hash <- function(dictionary) {
      folders <- definition_folders(revision$privacy_policy, dictionary)
      definitions_sha256(rules$definitions_dir, folders)
    }
    # A policy whose files are gone or changed would be recorded with a wrong hash.
    if (hash(revision$dictionary) != revision$definitions_sha256) {
      ingest_abort("definition_invalid")
    }
    rules$sha256 <- hash(rules$versions$dictionary)
  }
  rules$versions[read_with] <- as.list(revision[read_with])
  rules
}

# The whole recording is replaced or nothing is. Children go with their recording.
#
# A file that is not accepted never replaces an earlier recording, which stays and is marked by
# the view core_recording_states. But samples that are in use and turn out to come from a file
# that contradicts its activity are taken out of use. Their blocks stay, so they can be put back
# without a download.
save_recording <- function(con, rules, entity, revision, result) {
  if (is_suppressed(con, entity$source_id, "activity", entity$identity_key)) {
    return("suppressed")
  }
  activity <- db_query(
    con, "SELECT a.observation_id, o.current_version_id AS version_id, a.start_utc,
                 a.elapsed_duration_s, a.source_type_key,
                 c.raw_revision_id, p.dictionary, p.normalization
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
  identity <- save_identity_check(
    con, rules$identity, revision$raw_revision_id, activity, result$evidence
  )
  if (!identity %in% IDENTITY_ACCEPTED) {
    if (identity == "conflict") {
      db_execute(
        con, "DELETE FROM core_activity_recordings
              WHERE observation_id = ? AND raw_revision_id = ?",
        activity$observation_id, revision$raw_revision_id
      )
    }
    return(list(outcome = "withheld", reason = identity))
  }
  if (activity$raw_revision_id %in% revision$raw_revision_id &&
        activity$dictionary == rules$versions$dictionary &&
        activity$normalization == rules$versions$normalization) {
    return("unchanged")
  }
  id <- activity$observation_id
  rules <- interpretation_rules(rules, revision)
  pipeline <- pipeline_version_id(con, rules)
  # New rules can find other problems in the same blocks.
  validate_revision(con, rules, pipeline, revision$raw_revision_id, result$issues)
  counts <- c(length(result$samples[[1]]), length(result$laps[[1]]))
  db_execute(con, "DELETE FROM core_activity_recordings WHERE observation_id = ?", id)
  db_execute(
    con, "INSERT INTO core_activity_recordings VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
    id, revision$raw_revision_id, pipeline, result$time_base_utc,
    result$time_resolution_ms, counts[1], counts[2], revision$validation, result$profile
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
