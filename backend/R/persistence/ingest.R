# Saving one page of a provider's answer. All preparation happens before the write
# transaction, and the transaction saves the whole page or nothing.

# `text` is the unparsed answer, or NULL for "no data". It must be the text itself:
# an identifier that was parsed as a number before cannot be repaired here.
# Returns the counts of this page. `then(records, counts)` runs inside the same transaction, with
# the identity, status and revision of each record, so that what follows from a page is saved
# with it or not at all.
ingest_page <- function(con, rules, batch_id, text, retrieved_at, then = NULL) {
  if (!identical(retrieved_at, paste0(strict_time(sub("Z$", "", retrieved_at)), "Z"))) {
    ingest_abort("invalid_argument")
  }
  operation <- running_batch(con, batch_id)$operation
  page <- resolve_page(
    lapply(page_items(operation, text), prepare_record, operation = operation, rules = rules),
    operation
  )
  ingest_transaction(con, function() {
    batch <- running_batch(con, batch_id)
    pipeline <- pipeline_version_id(con, rules)
    results <- lapply(page$records, function(record) {
      save_record(con, rules, pipeline, batch, record, retrieved_at)
    })
    status <- vapply(results, `[[`, "", "status")
    counts <- list(
      records_received = length(results) + page$repeats,
      records_unchanged = sum(status == "unchanged"),
      revisions_added = sum(status == "added"),
      records_quarantined = sum(vapply(results, `[[`, TRUE, "quarantined")),
      records_suppressed = sum(status == "suppressed"),
      unlisted_fields = sum(vapply(page$records, `[[`, 1L, "unlisted"))
    )
    db_execute(
      con, "UPDATE meta_ingestion_batches SET
              pages_committed = pages_committed + 1,
              records_received = records_received + ?,
              records_unchanged = records_unchanged + ?,
              revisions_added = revisions_added + ?,
              records_quarantined = records_quarantined + ?,
              records_suppressed = records_suppressed + ?,
              unlisted_fields = unlisted_fields + ?,
              last_progress_at = ?
            WHERE batch_id = ?",
      counts$records_received, counts$records_unchanged, counts$revisions_added,
      counts$records_quarantined, counts$records_suppressed, counts$unlisted_fields,
      utc_now(), batch_id
    )
    if (!is.null(then)) {
      records <- data.frame(
        identity_key = vapply(page$records, `[[`, "", "identity_key"), status = status,
        revision_id = vapply(results, function(r) as.integer(c(r$revision_id, NA))[1], 0L)
      )
      then(records, counts)
    }
    counts
  })
}

page_items <- function(operation, text) {
  if (is.null(text)) {
    return(list())
  }
  body <- parse_source_json(text)
  if (operation == "activity_detail") {
    return(list(body))
  }
  # A repeated name in the envelope would hide a list.
  if (is_json_object(body) && anyDuplicated(names(body))) {
    ingest_abort("invalid_input")
  }
  tryCatch(garmin_items(operation, body), garmin_error = function(e) ingest_abort("invalid_input"))
}

save_record <- function(con, rules, pipeline, batch, record, retrieved_at) {
  operation <- batch$operation
  # The original file is a third form of an activity.
  domain <- if (operation == RECORDING_OPERATION) "activity" else RAW_OPERATIONS[[operation]]$domain
  if (is_suppressed(con, batch$source_id, domain, record$known_key)) {
    return(list(status = "suppressed", quarantined = FALSE))
  }
  raw_record_id <- raw_record_for(con, batch$source_id, operation, domain, record$identity_key)
  revisions <- db_query(con, "
    SELECT v.raw_revision_id, v.revision_number, v.payload_sha256, v.source_updated_at_utc,
           v.raw_revision_id IS r.current_revision_id AS is_current,
           p.privacy_policy, p.serialization,
           (SELECT max(retrieved_at_utc) FROM raw_retrievals t
            WHERE t.raw_revision_id = v.raw_revision_id) AS last_seen_at
    FROM raw_record_revisions v
    JOIN raw_records r USING (raw_record_id)
    JOIN meta_pipeline_versions p USING (pipeline_version_id)
    WHERE raw_record_id = ? ORDER BY v.revision_number DESC", raw_record_id)
  current <- revisions[revisions$is_current == 1, ]
  # Superset's own order of reading decides. A page that was read earlier but
  # saved later adds history and never becomes current. Synchronization saves each answer before
  # it asks for the next, so its order is certain, also if the clock was ahead before.
  late <- nrow(current) == 1 && is.na(batch$sync_work_id) && retrieved_at < current$last_seen_at

  revision_id <- same_content(con, rules, if (late) revisions else current, record)
  is_new <- is.null(revision_id)
  if (is_new) {
    cause <- change_cause(con, rules, operation, current, record)
    revision_id <- db_query(con, "
      INSERT INTO raw_record_revisions
        (raw_record_id, revision_number, change_cause, arrival, first_retrieved_at,
         source_updated_at_utc, schema_reference, pipeline_version_id, payload_sha256, payload)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING raw_revision_id",
      raw_record_id, max(0L, revisions$revision_number) + 1L, cause,
      if (late) "late" else "in_order", retrieved_at, record$updated_at,
      if (is.null(record$schema)) {
        paste0(GARMIN_SCHEMA, "#", GARMIN_OPERATIONS[[operation]]$schema)
      } else {
        record$schema
      }, pipeline,
      record$sha256, record$payload
    )$raw_revision_id
    if (!late) {
      db_execute(
        con, "UPDATE raw_records SET current_revision_id = ? WHERE raw_record_id = ?",
        revision_id, raw_record_id
      )
    }
  }
  # Seen before in this batch, for example when a page is saved twice. There is one
  # row for each batch, and it keeps the latest time.
  repeated <- nrow(db_query(
    con, "SELECT 1 FROM raw_retrievals WHERE raw_revision_id = ? AND batch_id = ?",
    revision_id, batch$batch_id
  )) > 0
  db_execute(
    con, "INSERT INTO raw_retrievals (raw_revision_id, batch_id, retrieved_at_utc)
          VALUES (?, ?, ?) ON CONFLICT DO UPDATE
          SET retrieved_at_utc = max(retrieved_at_utc, excluded.retrieved_at_utc)",
    revision_id, batch$batch_id, retrieved_at
  )
  outcome <- validate_revision(con, rules, pipeline, revision_id, record$issues)
  status <- if (is_new) "added" else if (repeated) "repeated" else "unchanged"
  list(
    status = status, quarantined = status != "repeated" && outcome == "quarantined",
    revision_id = revision_id
  )
}

is_suppressed <- function(con, source_id, domain, identity_key) {
  nrow(db_query(
    con, "SELECT 1 FROM meta_deletion_suppressions
          WHERE source_id = ? AND domain = ? AND identity_key = ?", source_id, domain, identity_key
  )) > 0
}

raw_record_for <- function(con, source_id, operation, domain, identity_key) {
  db_execute(
    con, "INSERT INTO raw_records (source_id, operation, domain, identity_key)
          VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING", source_id, operation, domain, identity_key
  )
  db_query(
    con, "SELECT raw_record_id FROM raw_records
          WHERE source_id = ? AND operation = ? AND identity_key = ?",
    source_id, operation, identity_key
  )$raw_record_id
}

# The newest revision with the same payload and the same problems found by the
# filter, or NULL. The problems count, because a dropped value leaves the same
# payload as an absent one. Hashes are only compared within one serialization. A revision that
# was damaged does not count: the content is saved again, and the damaged one stays as it is.
same_content <- function(con, rules, revisions, record) {
  for (row in seq_len(nrow(revisions))) {
    revision <- revisions[row, ]
    same <- revision$payload_sha256 == record$sha256 &&
      revision$serialization == rules$versions$serialization
    if (same && (revision$privacy_policy != rules$versions$privacy_policy ||
                   issue_text(filter_issues(con, revision$raw_revision_id)) ==
                     issue_text(record$issues)) &&
          revision_intact(con, revision$raw_revision_id)) {
      return(revision$raw_revision_id)
    }
  }
  NULL
}

# Did the provider change the record, or only Superset's rules? If the rules differ,
# both payloads are reduced to what both policies keep, written the same way, and
# compared.
change_cause <- function(con, rules, operation, current, record) {
  if (nrow(current) == 0) {
    return("initial")
  }
  if (!revision_intact(con, current$raw_revision_id)) {
    return("undetermined")
  }
  same_rules <- current$privacy_policy == rules$versions$privacy_policy &&
    current$serialization == rules$versions$serialization
  if (operation == RECORDING_OPERATION) {
    return(if (same_rules && decoded_with(con, rules, current)) "provider" else "undetermined")
  }
  if (same_rules) {
    return("provider")
  }
  old_policy <- tryCatch(
    load_storage_policy(rules$definitions_dir, current$privacy_policy)[[operation]],
    ingest_error = function(e) NULL
  )
  if (is.null(old_policy)) {
    return("undetermined")
  }
  common <- function(payload) {
    kept <- filter_record(parse_source_json(payload), old_policy)$payload
    canonical_json(filter_record(kept, rules$policy[[operation]])$payload)
  }
  if (common(stored_payload(con, current$raw_revision_id)) != common(record$payload)) {
    "provider"
  } else if (current$privacy_policy != rules$versions$privacy_policy) {
    "policy"
  } else {
    "serialization"
  }
}

# Has the present decoder produced this revision too? Without the original file, a change
# that comes together with another decoder cannot be told from a change by Garmin.
decoded_with <- function(con, rules, current) {
  nrow(db_query(
    con, "SELECT 1 FROM raw_validations JOIN meta_pipeline_versions USING (pipeline_version_id)
          WHERE raw_revision_id = ? AND validation = ?",
    current$raw_revision_id, rules$versions$validation
  )) > 0
}

# The text of a revision, exactly as it was saved. Whatever interprets stored records reads them
# here or asks payload_intact() first. For recordings, read_manifest() does the same. The hash
# shows damage, but not a change by somebody who also changes the hash.
stored_payload <- function(con, revision_id) {
  row <- db_query(
    con, "SELECT payload, payload_sha256 FROM raw_record_revisions WHERE raw_revision_id = ?",
    revision_id
  )
  if (nrow(row) != 1 || !identical(sha256_text(row$payload), row$payload_sha256)) {
    ingest_abort("payload_damaged")
  }
  row$payload
}

payload_intact <- function(con, revision_id) {
  tryCatch(
    is.character(stored_payload(con, revision_id)), ingest_payload_damaged = function(e) FALSE
  )
}

# Also the samples and laps, if the revision is a recording.
revision_intact <- function(con, revision_id) {
  operation <- db_query(
    con, "SELECT operation FROM raw_record_revisions JOIN raw_records USING (raw_record_id)
          WHERE raw_revision_id = ?", revision_id
  )$operation
  payload_intact(con, revision_id) && (operation != RECORDING_OPERATION || tryCatch(
    is.list(read_blocks(con, revision_id)), ingest_block_damaged = function(e) FALSE
  ))
}

# ---- Validation -----------------------------------------------------------------

# Check a revision once for each version of the validation rules, and return the
# outcome. Earlier results stay. For a recording, the check includes its interpretation,
# so there is one for each combination of rules.
validate_revision <- function(con, rules, pipeline, revision_id, carried) {
  known <- db_query(
    con, "SELECT outcome FROM raw_validations v JOIN meta_pipeline_versions p
            USING (pipeline_version_id)
          WHERE raw_revision_id = ? AND
            CASE WHEN ? = ? THEN pipeline_version_id = ? ELSE p.validation = ? END",
    revision_id, rules$versions$serialization, BLOCK_ENCODING, pipeline, rules$versions$validation
  )
  if (nrow(known) > 0) {
    return(known$outcome[1])
  }
  revision <- db_query(con, "
    SELECT v.source_updated_at_utc, r.operation,
      (SELECT e.source_updated_at_utc FROM raw_record_revisions e
       WHERE e.raw_record_id = v.raw_record_id AND e.arrival = 'in_order'
         AND v.arrival = 'in_order'
         AND e.revision_number < v.revision_number
       ORDER BY e.revision_number DESC LIMIT 1) AS previous_update
    FROM raw_record_revisions v JOIN raw_records r USING (raw_record_id)
    WHERE v.raw_revision_id = ? ", revision_id)
  result <- rules$validate(
    parse_source_json(stored_payload(con, revision_id)), revision$operation, carried,
    revision$source_updated_at_utc, revision$previous_update
  )
  validation_id <- db_query(
    con, "INSERT INTO raw_validations
            (raw_revision_id, pipeline_version_id, outcome, validated_at)
          VALUES (?, ?, ?, ?) RETURNING raw_validation_id",
    revision_id, pipeline, result$outcome, utc_now()
  )$raw_validation_id
  for (row in seq_len(nrow(result$issues))) {
    db_execute(
      con, "INSERT INTO raw_validation_issues VALUES (?, ?, ?)",
      validation_id, result$issues$path[row], result$issues$code[row]
    )
  }
  result$outcome
}

# What the filter found when the revision was read.
filter_issues <- function(con, revision_id) {
  issues <- db_query(con, "
    SELECT field_path AS path, issue_code AS code FROM raw_validation_issues
    WHERE raw_validation_id =
      (SELECT min(raw_validation_id) FROM raw_validations WHERE raw_revision_id = ?)", revision_id)
  issues[issues$code %in% FILTER_ISSUES, ]
}

# Apply new validation rules to everything already stored, or to one entity. Returns
# how many revisions were checked. It can be repeated, and continues where it stopped. A damaged
# revision gets no result, and usable_revisions() deals with it.
revalidate_revisions <- function(con, rules, entity = NULL) {
  waiting <- "
    SELECT v.raw_revision_id AS id FROM raw_record_revisions v JOIN raw_records r
      USING (raw_record_id)
    WHERE r.operation <> 'original_file' AND NOT EXISTS (
      SELECT 1 FROM raw_validations a JOIN meta_pipeline_versions p USING (pipeline_version_id)
      WHERE a.raw_revision_id = v.raw_revision_id AND p.validation = ?)"
  validation <- rules$versions$validation
  waiting <- if (is.null(entity)) {
    db_query(con, waiting, validation)$id
  } else {
    db_query(
      con, paste(waiting, "AND r.source_id = ? AND r.domain = ? AND r.identity_key = ?"),
      validation, entity$source_id, entity$domain, entity$identity_key
    )$id
  }
  checked <- vapply(waiting, function(revision_id) {
    ingest_transaction(con, function() {
      intact <- payload_intact(con, revision_id)
      if (intact) {
        validate_revision(
          con, rules, pipeline_version_id(con, rules), revision_id, filter_issues(con, revision_id)
        )
      }
      intact
    })
  }, TRUE)
  sum(checked)
}
