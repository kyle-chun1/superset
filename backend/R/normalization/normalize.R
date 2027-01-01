# Saving interpretations. Each observation is read and interpreted first, and then
# written in one short transaction that checks that nothing it was based on changed.

NORMALIZATION_ATTEMPTS <- 3L

# Normalize everything that a batch has read, or everything stored. Both can be
# repeated at any time: without a new source revision or new rules, nothing is
# written. A failure concerns one observation, leaves its earlier version and the raw
# layer as they were, and is reported.
#
# Returns one row for each observation: its key, the outcome (created, changed,
# unchanged, suppressed, not_normalized or failed) and a reason code.
normalize_batch <- function(con, rules, batch_id) {
  normalize_entities(con, rules, db_query(con, "
    SELECT DISTINCT r.source_id, r.domain, r.identity_key
    FROM raw_retrievals t
    JOIN raw_record_revisions v USING (raw_revision_id)
    JOIN raw_records r USING (raw_record_id)
    WHERE t.batch_id = ? ORDER BY 1, 2, 3", batch_id))
}

normalize_all <- function(con, rules) {
  revalidate_revisions(con, rules)
  rules$all_again <- TRUE
  normalize_entities(con, rules, db_query(con, "
    SELECT DISTINCT source_id, domain, identity_key FROM raw_records ORDER BY 1, 2, 3"))
}

normalize_entities <- function(con, rules, entities) {
  # Without an identity there is no observation, and HRV has no table yet.
  usable <- !startsWith(entities$identity_key, "unresolved:") &
    entities$domain %in% names(CANONICAL_TABLES)
  entities <- entities[usable, ]
  ingest_transaction(con, function() register_metrics(con, rules$dictionary))
  results <- lapply(seq_len(nrow(entities)), function(row) {
    tryCatch(
      normalize_observation(con, rules, as.list(entities[row, ])),
      ingest_error = function(e) list(outcome = "failed", reason = e$code)
    )
  })
  entities$outcome <- vapply(results, `[[`, "", "outcome")
  entities$reason <- vapply(results, function(r) c(r$reason, NA_character_)[1], "")
  rownames(entities) <- NULL
  entities
}

normalize_observation <- function(con, rules, entity) {
  # The other form of an activity may still have results of older rules only.
  revalidate_revisions(con, rules, entity)
  for (attempt in seq_len(NORMALIZATION_ATTEMPTS)) {
    inputs <- usable_revisions(con, rules, entity)
    if (nrow(inputs) == 0) {
      return(list(outcome = "not_normalized", reason = "no_usable_revision"))
    }
    result <- interpret(
      entity$domain, entity$identity_key, read_sources(con, inputs), rules$dictionary
    )
    if (!is.null(result$problem)) {
      return(list(outcome = "not_normalized", reason = result$problem))
    }
    saved <- ingest_transaction(con, function() {
      # Somebody saved a page in between. Start again with what is there now.
      if (identical(usable_revisions(con, rules, entity), inputs)) {
        save_interpretation(con, rules, entity, inputs, result)
      }
    })
    if (!is.null(saved)) {
      return(list(outcome = saved))
    }
  }
  ingest_abort("stale_input")
}

# For each operation, the newest revision that arrived in order and is not
# quarantined under these rules. A bad new revision therefore leaves the last good one
# in use. One without a result is damaged. It counts, so that reading it fails and nothing older
# takes its place.
usable_revisions <- function(con, rules, entity) {
  db_query(
    con, "SELECT operation, raw_revision_id, raw_validation_id FROM (
      SELECT r.operation, v.raw_revision_id, a.raw_validation_id,
             row_number() OVER (PARTITION BY r.raw_record_id ORDER BY v.revision_number DESC) AS n
      FROM raw_records r
      JOIN raw_record_revisions v USING (raw_record_id)
      LEFT JOIN raw_validations a ON a.raw_revision_id = v.raw_revision_id
        AND a.pipeline_version_id IN
          (SELECT pipeline_version_id FROM meta_pipeline_versions WHERE validation = ?)
      WHERE r.source_id = ? AND r.domain = ? AND r.identity_key = ?
        AND r.operation <> 'original_file' AND v.arrival = 'in_order'
        AND a.outcome IS NOT 'quarantined')
    WHERE n = 1 ORDER BY operation",
    rules$versions$validation, entity$source_id, entity$domain, entity$identity_key
  )
}

read_sources <- function(con, inputs) {
  sources <- lapply(seq_len(nrow(inputs)), function(row) {
    revision_id <- inputs$raw_revision_id[row]
    payload <- parse_source_json(stored_payload(con, revision_id))
    # Not damaged, so it was saved in between under other rules.
    if (is.na(inputs$raw_validation_id[row])) ingest_abort("stale_input")
    list(
      revision_id = revision_id,
      payload = payload,
      issues = db_query(con, "
        SELECT field_path AS path, issue_code AS code FROM raw_validation_issues
        WHERE raw_validation_id = ?", inputs$raw_validation_id[row])
    )
  })
  stats::setNames(sources, inputs$operation)
}

save_interpretation <- function(con, rules, entity, inputs, result) {
  if (is_suppressed(con, entity$source_id, entity$domain, entity$identity_key)) {
    return("suppressed")
  }
  snapshot <- snapshot_json(result)
  sha256 <- sha256_text(snapshot)
  pipeline <- pipeline_version_id(con, rules)
  zones <- timezone_rules_id(con)
  current <- current_version(con, entity)
  if (nrow(current) == 1) {
    if (current$snapshot_sha256 == sha256) {
      # The same result with these tables: noted beside the version, which never changes.
      if (isTRUE(rules$all_again) && !identical(current$timezone_rules_id, zones)) {
        db_execute(
          con, "UPDATE core_observations SET timezone_rules_id = ? WHERE observation_id = ?",
          zones, current$observation_id
        )
      }
      return("unchanged")
    }
    # Only the time zone tables differ. The owner decides when history is interpreted again.
    other_tables <- !is.na(current$timezone_rules_id) && current$timezone_rules_id != zones
    if (other_tables && !isTRUE(rules$all_again) && current$pipeline_version_id == pipeline &&
          same_inputs(con, current$observation_version_id, inputs)) {
      return("unchanged")
    }
  }
  if (nrow(current) == 0) {
    observation_id <- db_query(
      con, "INSERT INTO core_observations (domain, source_id, identity_key)
            VALUES (?, ?, ?) RETURNING observation_id",
      entity$domain, entity$source_id, entity$identity_key
    )$observation_id
    cause <- "initial"
  } else {
    observation_id <- current$observation_id
    same_rules <- current$pipeline_version_id == pipeline &&
      current$timezone_rules_id %in% c(NA, zones)
    cause <- if (!same_rules && rules_explain_change(con, rules, entity, current, snapshot)) {
      "rules_changed"
    } else {
      "source_revision"
    }
  }
  version_id <- db_query(
    con, "INSERT INTO core_observation_versions
            (observation_id, version_number, cause, pipeline_version_id, created_at,
             snapshot_sha256, snapshot, timezone_rules_id)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?) RETURNING observation_version_id",
    observation_id, sum(current$version_number) + 1L, cause, pipeline, utc_now(), sha256, snapshot,
    zones
  )$observation_version_id
  for (revision_id in inputs$raw_revision_id) {
    db_execute(con, "INSERT INTO core_observation_lineage VALUES (?, ?)", version_id, revision_id)
  }
  db_execute(
    con, "UPDATE core_observations SET current_version_id = ?, timezone_rules_id = ?
          WHERE observation_id = ?", version_id, zones, observation_id
  )
  write_current_rows(con, rules, entity$domain, observation_id, result)
  if (nrow(current) == 0) "created" else "changed"
}

same_inputs <- function(con, version_id, inputs) {
  used <- db_query(
    con, "SELECT raw_revision_id AS id FROM core_observation_lineage
          WHERE observation_version_id = ?", version_id
  )$id
  setequal(used, inputs$raw_revision_id)
}

# Would the new rules give the new result from the old revisions alone? If one of them is damaged,
# that cannot be shown.
rules_explain_change <- function(con, rules, entity, current, snapshot) {
  inputs <- db_query(
    con, "SELECT r.operation, l.raw_revision_id, a.raw_validation_id
          FROM core_observation_lineage l
          JOIN raw_record_revisions v USING (raw_revision_id)
          JOIN raw_records r USING (raw_record_id)
          JOIN raw_validations a USING (raw_revision_id)
          JOIN meta_pipeline_versions p ON p.pipeline_version_id = a.pipeline_version_id
          WHERE l.observation_version_id = ? AND p.validation = ? AND a.outcome <> 'quarantined'
          ORDER BY r.operation",
    current$observation_version_id, rules$versions$validation
  )
  if (!all(vapply(inputs$raw_revision_id, function(id) payload_intact(con, id), TRUE))) {
    return(FALSE)
  }
  result <- interpret(
    entity$domain, entity$identity_key, read_sources(con, inputs), rules$dictionary
  )
  is.null(result$problem) && snapshot_json(result) == snapshot
}

current_version <- function(con, entity) {
  db_query(
    con, "SELECT o.observation_id, v.observation_version_id, v.version_number, v.snapshot_sha256,
           v.pipeline_version_id, coalesce(o.timezone_rules_id, v.timezone_rules_id)
             AS timezone_rules_id
    FROM core_observations o
    JOIN core_observation_versions v ON v.observation_version_id = o.current_version_id
    WHERE o.source_id = ? AND o.domain = ? AND o.identity_key = ?",
    entity$source_id, entity$domain, entity$identity_key
  )
}

# A full record of one interpretation, in the same fixed form as raw payloads. NULL
# columns are left out, so a column added later does not change old observations.
snapshot_json <- function(result) {
  present <- function(values) {
    values <- Filter(Negate(is.null), values)
    if (length(values) == 0) stats::setNames(list(), character()) else values
  }
  statuses <- lapply(result$statuses, function(s) list(status = s$status, reason = s$reason))
  names(statuses) <- vapply(result$statuses, `[[`, "", "metric")
  canonical_json(list(values = lapply(result$tables, present), statuses = present(statuses)))
}

# The present values, for ordinary queries. Column names come from the definitions
# and this file, never from data.
write_current_rows <- function(con, rules, domain, observation_id, result) {
  if (domain == "activity" && is.null(result$tables[[RUNNING_TABLE]])) {
    db_execute(con, "DELETE FROM core_running_activities WHERE observation_id = ?", observation_id)
  }
  # The main table first, because the running table refers to it.
  main <- CANONICAL_TABLES[[domain]]$table
  for (table in union(main, names(result$tables))) {
    # Every column, so that nothing of an earlier interpretation remains.
    columns <- setdiff(DBI::dbListFields(con, table), c("observation_id", "domain"))
    values <- lapply(columns, function(column) {
      value <- result$tables[[table]][[column]]
      if (is.null(value)) NA else value
    })
    sql <- sprintf(
      "INSERT INTO %s (observation_id, %s) VALUES (?%s)
       ON CONFLICT (observation_id) DO UPDATE SET %s",
      table, paste(columns, collapse = ", "), strrep(", ?", length(columns)),
      paste0(columns, " = excluded.", columns, collapse = ", ")
    )
    do.call(db_execute, c(list(con, sql, observation_id), values))
  }
  db_execute(con, "DELETE FROM core_measurement_status WHERE observation_id = ?", observation_id)
  for (status in result$statuses) {
    db_execute(
      con, "INSERT INTO core_measurement_status VALUES (?, ?, ?, ?, ?, ?)",
      observation_id, status$metric, domain, status$status, status$reason, status$revision_id
    )
  }
}
