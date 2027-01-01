# Removing a field from history, after the owner has approved a storage policy without it. This
# changes old revisions, on purpose, and is no new revision of the provider: the number, the cause
# and the times of a revision stay, and meta_redacted_revisions says what happened to it.
#
# The steps are those of a deletion. Damaged content is never changed, because a new hash would
# make it look sound.

# Results that other values are worked out from. Removing one of these would leave its traces in
# the others, so that needs new code first.
CONTEXT_COLUMNS <- paste0(
  c(
    "core_activities.source_type_key", "core_activities.start_utc", "core_activities.start_local",
    "core_activities.end_utc", "core_activities.time_zone", "core_sleep_sessions.rem_capable"
  )
)

# Fields that an earlier policy allowed and the present one does not.
revoked_fields <- function(con, rules) {
  used <- db_query(con, "SELECT DISTINCT privacy_policy FROM meta_pipeline_versions")[[1]]
  fields <- lapply(used[grepl("^[0-9]+$", used)], function(version) {
    policy <- load_storage_policy(rules$definitions_dir, version)
    do.call(rbind, lapply(names(policy), function(operation) {
      gone <- setdiff(names(policy[[operation]]$fields), names(rules$policy[[operation]]$fields))
      data.frame(operation = rep(operation, length(gone)), field_path = gone)
    }))
  })
  fields <- unique(do.call(rbind, c(list(data.frame(
    operation = character(), field_path = character()
  )), fields)))
  known <- db_query(con, "SELECT operation, field_path FROM meta_redactions")
  key <- function(f) paste(f$operation, f$field_path)
  fields <- fields[!key(fields) %in% key(known), ]
  fields[order(fields$operation, fields$field_path, method = "radix"), ]
}

# Does another result, the identity or the check of a recording depend on it? The blocks of a
# recording have a policy of their own, which this does not change.
redaction_supported <- function(dictionaries, fields) {
  all(vapply(seq_len(nrow(fields)), function(row) {
    operation <- fields$operation[row]
    path <- fields$field_path[row]
    spec <- RAW_OPERATIONS[[operation]]
    fixed <- c(spec$identity, spec$required, spec$local, spec$utc, spec$updated)
    compared <- sub("^[$][.]", "", RECORDING_FIELDS[[operation]])
    columns <- vapply(field_metrics(dictionaries, operation, path), `[[`, "", "column")
    !is.null(spec) && !path %in% c(fixed, compared) && !any(columns %in% CONTEXT_COLUMNS)
  }, TRUE))
}

# Every dictionary that an interpretation was made with. The present one no longer has a field that
# the policy has lost, so it cannot say where the older ones have put it.
used_dictionaries <- function(con, rules) {
  used <- db_query(con, "SELECT DISTINCT dictionary FROM meta_pipeline_versions")[[1]]
  used <- used[grepl("^[0-9]+$", used)]
  found <- lapply(used, function(version) {
    tryCatch(
      load_dictionary(rules$definitions_dir, version),
      ingest_error = function(e) maintenance_abort("redaction_unsupported")
    )
  })
  stats::setNames(found, used)
}

# The measurements with this source, each with the dictionary that says so.
field_metrics <- function(dictionaries, operation, path) {
  unlist(lapply(dictionaries, function(dictionary) {
    found <- Filter(function(metric) {
      any(vapply(metric$sources, function(source) {
        source$operation == operation && source$path == path
      }, TRUE))
    }, usable_metrics(dictionary, RAW_OPERATIONS[[operation]]$domain))
    lapply(found, function(metric) {
      list(metric = metric$metric, column = metric$column, dictionary = dictionary$version)
    })
  }), recursive = FALSE, use.names = FALSE)
}

preview_redaction <- function(con, rules) {
  fields <- revoked_fields(con, rules)
  if (nrow(fields) == 0) maintenance_abort("redaction_none")
  dictionaries <- used_dictionaries(con, rules)
  if (!redaction_supported(dictionaries, fields)) maintenance_abort("redaction_unsupported")
  # A damaged text can hold the value under a name that is no longer recognized. So nothing is noted
  # if anything of these kinds is damaged. The owner has to look at that first.
  for (operation in unique(fields$operation)) check_texts(con, operation)
  affected <- lapply(seq_len(nrow(fields)), function(row) {
    field_holders(con, dictionaries, fields$operation[row], fields$field_path[row])
  })
  revisions <- sort(unique(unlist(lapply(affected, `[[`, "revisions"))))
  versions <- sort(unique(unlist(lapply(affected, `[[`, "versions"))))
  hashes <- vapply(revisions, function(id) sha256_text(stored_payload(con, id)), "")
  snapshots <- vapply(versions, function(id) sha256_text(stored_snapshot(con, id)$snapshot), "")
  observations <- rows_for(con, versions, "
    SELECT observation_id FROM core_observation_versions WHERE observation_version_id = ?")
  preview <- list(
    kind = "redaction", fields = fields,
    counts = list(
      fields = nrow(fields), revisions = length(revisions), versions = length(versions),
      observations = length(unique(observations$observation_id))
    )
  )
  with_confirmation(con, preview, list(
    fields, rules$versions$privacy_policy, revisions, hashes, versions, snapshots
  ))
}

check_texts <- function(con, operation) {
  revisions <- db_query(
    con, "SELECT raw_revision_id AS id FROM raw_record_revisions JOIN raw_records
            USING (raw_record_id) WHERE operation = ?", operation
  )$id
  for (id in revisions) stored_payload(con, id)
  versions <- db_query(
    con, "SELECT observation_version_id AS id FROM core_observation_versions JOIN core_observations
            USING (observation_id) WHERE domain = ?", operation_domain(operation)
  )$id
  for (id in versions) stored_snapshot(con, id)
}

redact_history <- function(con, config, backup, source_root, rules, confirmation) {
  preview <- preview_redaction(con, rules)
  require_confirmation(preview, confirmation)
  dir <- prepare_privacy_operation(con, config, backup, source_root)
  ingest_transaction(con, function() {
    id <- begin_privacy_operation(con, "privacy_policy")
    for (row in seq_len(nrow(preview$fields))) {
      db_execute(
        con, "INSERT INTO meta_redactions VALUES (?, ?, ?, ?)", id, preview$fields$operation[row],
        preview$fields$field_path[row], rules$versions$privacy_policy
      )
    }
    announce_directives(con)
  })
  c(preview["counts"], finish_privacy_operations(con, config, backup, dir, rules))
}

# Where is a field stored? In revisions, also as a null or as a noted problem, and in every
# interpretation that could have its value: made with a dictionary that reads this field, from a
# revision of this kind. Another source can have stated the same value, which cannot be told.
field_holders <- function(con, dictionaries, operation, path) {
  revisions <- db_query(
    con, "SELECT v.raw_revision_id AS id FROM raw_record_revisions v
            JOIN raw_records r USING (raw_record_id)
          WHERE r.operation = ?1 AND (json_type(v.payload, ?2) IS NOT NULL OR EXISTS (
            SELECT 1 FROM raw_validations JOIN raw_validation_issues USING (raw_validation_id)
            WHERE raw_revision_id = v.raw_revision_id AND field_path = ?3))",
    operation, paste0("$.", path), path
  )$id
  versions <- lapply(field_metrics(dictionaries, operation, path), function(metric) {
    db_query(
      con, "SELECT observation_version_id AS id FROM core_observation_versions v
              JOIN meta_pipeline_versions USING (pipeline_version_id)
            WHERE dictionary = ?1
              AND (json_type(snapshot, ?2) IS NOT NULL OR json_type(snapshot, ?3) IS NOT NULL)
              AND (NOT EXISTS (SELECT 1 FROM core_observation_lineage l
                               WHERE l.observation_version_id = v.observation_version_id)
                   OR EXISTS (SELECT 1 FROM core_observation_lineage l
                                JOIN raw_record_revisions USING (raw_revision_id)
                                JOIN raw_records USING (raw_record_id)
                              WHERE l.observation_version_id = v.observation_version_id
                                AND operation = ?4))",
      metric$dictionary, paste0("$.values.", metric$column),
      sprintf('$.statuses."%s"', metric$metric), operation
    )$id
  })
  list(revisions = sort(revisions), versions = unique(unlist(versions)))
}

# Inside the transaction with the exception. Every hash is checked before it is replaced.
redact_fields <- function(con, rules, id, fields) {
  dictionaries <- used_dictionaries(con, rules)
  if (!redaction_supported(dictionaries, fields)) maintenance_abort("redaction_unsupported")
  for (row in seq_len(nrow(fields))) {
    operation <- fields$operation[row]
    path <- fields$field_path[row]
    holders <- field_holders(con, dictionaries, operation, path)
    for (revision_id in holders$revisions) {
      redact_revision(con, rules, id, revision_id, operation, path)
    }
    for (metric in field_metrics(dictionaries, operation, path)) {
      for (version_id in holders$versions) {
        redact_version(con, version_id, metric)
        redact_current_rows(con, version_id, metric)
      }
    }
    observations <- rows_for(con, holders$versions, "
      SELECT observation_id FROM core_observation_versions WHERE observation_version_id = ?")
    for (invalidate in DERIVED_RESULTS) invalidate(con, unique(observations$observation_id))
  }
}

redact_revision <- function(con, rules, id, revision_id, operation, path) {
  payload <- parse_exactly(stored_payload(con, revision_id))
  kept <- without_path(
    payload, strsplit(path, ".", fixed = TRUE)[[1]], rules$policy[[operation]]$parents
  )
  text <- canonical_json(kept)
  db_execute(
    con, "UPDATE raw_record_revisions SET payload = ?, payload_sha256 = ?
          WHERE raw_revision_id = ?", text, sha256_text(text), revision_id
  )
  db_execute(
    con, "DELETE FROM raw_validation_issues WHERE field_path = ? AND raw_validation_id IN
            (SELECT raw_validation_id FROM raw_validations WHERE raw_revision_id = ?)",
    path, revision_id
  )
  db_execute(
    con, "INSERT INTO meta_redacted_revisions VALUES (?, ?) ON CONFLICT DO NOTHING",
    revision_id, id
  )
  renew_unresolved_key(con, revision_id, text)
}

# A record without an identity has a hash of its content as its key. That of the old content would
# still let somebody test a guess. The new one is what reading the same record today would give.
renew_unresolved_key <- function(con, revision_id, payload) {
  record <- as.list(db_query(
    con, "SELECT raw_record_id, source_id, operation, identity_key FROM raw_records
          JOIN raw_record_revisions USING (raw_record_id) WHERE raw_revision_id = ?", revision_id
  ))
  if (!startsWith(record$identity_key, "unresolved:")) {
    return(invisible())
  }
  key <- unresolved_key(list(payload = payload, issues = filter_issues(con, revision_id)))
  taken <- db_query(
    con, "SELECT 1 FROM raw_records WHERE source_id = ? AND operation = ? AND identity_key = ?
            AND raw_record_id <> ?", record$source_id, record$operation, key, record$raw_record_id
  )
  # Two records that only differed in the removed field.
  if (nrow(taken) > 0) key <- paste0(key, ":", record$raw_record_id)
  db_execute(
    con, "UPDATE raw_records SET identity_key = ? WHERE raw_record_id = ?", key,
    record$raw_record_id
  )
}

# The serialization must give the same text again, or something would change that nobody asked for.
parse_exactly <- function(text) {
  value <- parse_source_json(text)
  if (canonical_json(value) != text) maintenance_abort("redaction_unsupported")
  value
}

# An empty parent stays only if the policy still knows it, as if the record were read today.
without_path <- function(value, names, parents, prefix = "") {
  name <- names[1]
  if (!is.list(value) || !name %in% names(value)) {
    return(value)
  }
  if (length(names) == 1) {
    return(value[setdiff(names(value), name)])
  }
  here <- paste0(prefix, name)
  inner <- without_path(value[[name]], names[-1], parents, paste0(here, "."))
  if (is.list(inner) && length(inner) == 0 && !here %in% parents) {
    return(value[setdiff(names(value), name)])
  }
  value[name] <- list(inner)
  value
}

stored_snapshot <- function(con, version_id) {
  row <- db_query(
    con, "SELECT snapshot, snapshot_sha256 FROM core_observation_versions
          WHERE observation_version_id = ?", version_id
  )
  if (nrow(row) != 1 || !identical(sha256_text(row$snapshot), row$snapshot_sha256)) {
    ingest_abort("payload_damaged")
  }
  as.list(row)
}

redact_version <- function(con, version_id, metric) {
  value <- parse_exactly(stored_snapshot(con, version_id)$snapshot)
  column <- strsplit(metric$column, ".", fixed = TRUE)[[1]]
  value$values <- without_path(value$values, column, column[1])
  value$statuses <- value$statuses[setdiff(names(value$statuses), metric$metric)]
  text <- canonical_json(value)
  db_execute(
    con, "UPDATE core_observation_versions SET snapshot = ?, snapshot_sha256 = ?
          WHERE observation_version_id = ?", text, sha256_text(text), version_id
  )
}

# The next interpretation brings the value back if another field that is still allowed states it.
redact_current_rows <- function(con, version_id, metric) {
  observation <- db_query(
    con, "SELECT observation_id AS id FROM core_observations WHERE current_version_id = ?",
    version_id
  )$id
  if (length(observation) == 0) {
    return(invisible())
  }
  column <- strsplit(metric$column, ".", fixed = TRUE)[[1]]
  # Names from the dictionary, which check_metric() has checked.
  db_execute(con, sprintf(
    "UPDATE %s SET %s = NULL WHERE observation_id = ?", column[1], column[2]
  ), observation)
  db_execute(
    con, "DELETE FROM core_measurement_status WHERE metric_key = ? AND observation_id = ?",
    metric$metric, observation
  )
}

fields_removed <- function(con, rules, fields) {
  dictionaries <- used_dictionaries(con, rules)
  all(vapply(seq_len(nrow(fields)), function(row) {
    holders <- field_holders(con, dictionaries, fields$operation[row], fields$field_path[row])
    length(holders$revisions) == 0 && length(holders$versions) == 0
  }, TRUE))
}
