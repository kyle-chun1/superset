# Checks of stored data, and what follows from a failure. Nothing here repairs anything or
# adjusts a hash: that would only hide the damage.
#
# - quick: the structure of the file. Daily, and before each routine backup.
# - full: the structure with its indexes, and all references.
# - content: every stored text, block, version and pointer, the privacy directives, the ledger
#   and the newest backup. It can stop and go on, as long as nothing has changed in between.

CONTENT_CHECK_STEP <- 200L
FULL_CHECK_DAYS <- 31

# TRUE if sound. Structural damage stops all access, a broken reference stops all writing.
check_structure <- function(con, kind = c("quick", "full")) {
  kind <- match.arg(kind)
  path <- database_file(con)
  began <- utc_now()
  sound <- tryCatch(
    identical(DBI::dbGetQuery(con, sprintf(
      "PRAGMA %s", c(quick = "quick_check", full = "integrity_check")[[kind]]
    ))[[1]], "ok"),
    error = function(e) FALSE
  )
  if (!sound) {
    suspend_database(path, "access", "structure_damaged")
    return(FALSE)
  }
  broken <- if (kind == "full") nrow(DBI::dbGetQuery(con, "PRAGMA foreign_key_check")) else 0
  if (broken > 0) suspend_database(path, "writes", "references_broken")
  ingest_transaction(con, function() {
    db_execute(
      con, "INSERT INTO meta_integrity_checks
              (kind, state, started_at, finished_at, data_state, findings)
            VALUES (?, 'complete', ?, ?, ?, ?)", kind, began, utc_now(), data_state(con),
      as.character(jsonlite::toJSON(list(broken_references = broken), auto_unbox = TRUE))
    )
  })
  broken == 0
}

# Look at everything, for at most `seconds`. Returns list(state, findings). Only "complete" says
# something about the whole database.
check_content <- function(con, rules, seconds = 900, dir = NULL,
                          clock = function() proc.time()[["elapsed"]]) {
  until <- clock() + seconds
  state <- data_state(con)
  check <- start_content_check(con, state)
  findings <- jsonlite::fromJSON(check$findings, simplifyVector = FALSE)
  add <- function(name, n) {
    findings[[name]] <<- sum(unlist(findings[[name]]), n) # nolint: assignment_linter.
  }
  save <- function(state, progress) {
    ingest_transaction(con, function() {
      db_execute(
        con, "UPDATE meta_integrity_checks SET state = ?, progress = ?, findings = ?,
                finished_at = ? WHERE check_id = ?", state, progress,
        as.character(jsonlite::toJSON(findings, auto_unbox = TRUE)),
        if (state == "running") NA_character_ else utc_now(), check$check_id
      )
    })
  }
  finished <- FALSE
  progress <- check$progress
  on.exit(if (!finished) save("interrupted", progress))
  # Revisions first, then versions, in one row of numbers: -1 is the first version, and -2 what
  # follows version 1.
  for (part in c("revisions", "versions")) {
    if (part == "revisions" && progress < 0) next
    repeat {
      if (clock() > until) {
        return(list(state = "interrupted", findings = findings))
      }
      ids <- content_step(con, part, if (part == "versions") -progress - 1L else progress)
      if (length(ids) == 0) break
      for (id in ids) {
        if (part == "revisions") {
          if (!revision_intact(con, id)) {
            add(damaged_kind(con, id), 1)
          } else if (!only_approved_fields(con, rules, id)) {
            add("unapproved_fields", 1)
          }
        } else if (!version_intact(con, id)) {
          add("damaged_interpretations", 1)
        }
      }
      progress <- if (part == "revisions") max(ids) else -max(ids) - 1L
      save("running", progress)
    }
    if (part == "revisions") progress <- -1L
  }
  for (name in names(CONSISTENCY_QUERIES)) add(name, db_query(con, CONSISTENCY_QUERIES[[name]])$n)
  add("unfulfilled_directives", unfulfilled_directives(con, rules))
  ledger <- if (is.null(dir)) anchor_problem(con) else ledger_problem(con, dir)
  # An interrupted step is no damage. It stops everything by itself, and resume or backup ends it.
  add("ledger_mismatch", as.integer(!is.null(ledger) && ledger != "ledger_pending"))
  if (!is.null(dir)) add("damaged_backups", damaged_backups(con, dir))
  # Something wrote in between, so this says nothing about all of it.
  if (!identical(data_state(con), state)) {
    return(list(state = "interrupted", findings = findings))
  }
  finished <- TRUE
  save("complete", 0)
  suspend_for_findings(con, findings)
  list(state = "complete", findings = findings)
}

start_content_check <- function(con, state) {
  ingest_transaction(con, function() {
    last <- db_query(con, "SELECT * FROM meta_integrity_checks WHERE kind = 'content'
                           ORDER BY check_id DESC LIMIT 1")
    if (nrow(last) == 1 && last$state != "complete" && last$data_state == state) {
      db_execute(
        con, "UPDATE meta_integrity_checks SET state = 'running', finished_at = NULL
              WHERE check_id = ?", last$check_id
      )
      return(as.list(last))
    }
    as.list(db_query(
      con, "INSERT INTO meta_integrity_checks (kind, state, started_at, data_state)
            VALUES ('content', 'running', ?, ?) RETURNING *", utc_now(), state
    ))
  })
}

content_step <- function(con, part, after) {
  sql <- c(
    revisions = "SELECT raw_revision_id AS id FROM raw_record_revisions
                 WHERE raw_revision_id > ? ORDER BY 1 LIMIT ?",
    versions = "SELECT observation_version_id AS id FROM core_observation_versions
                WHERE observation_version_id > ? ORDER BY 1 LIMIT ?"
  )
  db_query(con, sql[[part]], after, CONTENT_CHECK_STEP)$id
}

damaged_kind <- function(con, revision_id) {
  if (payload_intact(con, revision_id)) "damaged_recordings" else "damaged_records"
}

# Can this interpretation be trusted? Its own text, and everything it was made from. What shows
# canonical values must leave out an observation whose current version fails this.
version_intact <- function(con, version_id) {
  tryCatch(
    {
      stored_snapshot(con, version_id)
      sources <- db_query(
        con, "SELECT raw_revision_id AS id FROM core_observation_lineage
              WHERE observation_version_id = ?", version_id
      )$id
      length(sources) > 0 && all(vapply(sources, function(id) payload_intact(con, id), TRUE))
    },
    ingest_error = function(e) FALSE
  )
}

CONSISTENCY_QUERIES <- list(
  # The current revision is the newest that was read in order.
  wrong_revision_pointers = "
    SELECT count(*) AS n FROM raw_records r WHERE current_revision_id IS NOT (
      SELECT raw_revision_id FROM raw_record_revisions v
      WHERE v.raw_record_id = r.raw_record_id AND arrival = 'in_order'
      ORDER BY revision_number DESC LIMIT 1)",
  wrong_version_pointers = "
    SELECT count(*) AS n FROM core_observations o WHERE current_version_id IS NOT (
      SELECT observation_version_id FROM core_observation_versions v
      WHERE v.observation_id = o.observation_id ORDER BY version_number DESC LIMIT 1)",
  missing_history = "
    SELECT (SELECT count(*) FROM (SELECT 1 FROM raw_record_revisions GROUP BY raw_record_id
              HAVING max(revision_number) <> count(*))) +
           (SELECT count(*) FROM (SELECT 1 FROM core_observation_versions GROUP BY observation_id
              HAVING max(version_number) <> count(*))) AS n",
  # An interpretation from records of something else.
  foreign_lineage = "
    SELECT count(*) AS n FROM core_observation_lineage
      JOIN core_observation_versions USING (observation_version_id)
      JOIN core_observations o USING (observation_id)
      JOIN raw_record_revisions USING (raw_revision_id)
      JOIN raw_records r USING (raw_record_id)
    WHERE r.source_id <> o.source_id OR r.domain <> o.domain OR r.identity_key <> o.identity_key",
  wrong_sample_counts = "
    SELECT count(*) AS n FROM core_activity_recordings c WHERE sample_count <>
      (SELECT count(*) FROM core_activity_samples s WHERE s.observation_id = c.observation_id)
      OR lap_count <>
      (SELECT count(*) FROM core_activity_laps l WHERE l.observation_id = c.observation_id)"
)

unfulfilled_directives <- function(con, rules) {
  ids <- db_query(con, "SELECT deletion_id FROM meta_deletions WHERE completed_at IS NOT NULL")[[1]]
  sum(!vapply(ids, function(id) directive_fulfilled(con, rules, id), TRUE))
}

damaged_backups <- function(con, dir) {
  known <- db_query(con, "SELECT backup_id, sha256, bytes FROM meta_backups
                          WHERE removed_at IS NULL")
  found <- list_backups(dir)
  place <- match(known$backup_id, found$backup_id)
  sum(vapply(seq_len(nrow(known)), function(row) {
    is.na(place[row]) || !backup_intact(dir, list(
      name = found$name[place[row]], sha256 = known$sha256[row], bytes = known$bytes[row]
    ))
  }, TRUE))
}

# One damaged record does not stop the others: reading it fails, and it is read again from the
# provider. Anything that says that deleted data is back, or that the ledger is not what it
# should be, stops all writing until the owner has looked.
suspend_for_findings <- function(con, findings) {
  path <- database_file(con)
  n <- function(name) sum(unlist(findings[[name]]))
  if (n("unfulfilled_directives") + n("unapproved_fields") > 0) {
    suspend_database(path, "writes", "privacy_violated")
  }
  if (n("ledger_mismatch") > 0) suspend_database(path, "writes", "ledger_inconsistent")
}

# All checks in a row, which is also the only way to lift a suspension after a failed one.
check_everything <- function(con, rules, dir, seconds = 900) {
  path <- database_file(con)
  if (!check_structure(con, "full")) {
    return(list(state = "failed", findings = list()))
  }
  result <- check_content(con, rules, seconds, dir)
  count <- function(name) sum(unlist(result$findings[[name]]))
  if (result$state == "complete") {
    passed <- c(
      "structure_damaged", "references_broken", "limit_exceeded",
      if (count("unfulfilled_directives") + count("unapproved_fields") == 0) "privacy_violated",
      if (!is.null(dir) && is.null(ledger_problem(con, dir))) "ledger_inconsistent"
    )
    lift_suspension(path, passed)
  }
  result
}

integrity_status <- function(con, now = Sys.time()) {
  last <- DBI::dbGetQuery(con, "
    SELECT kind, state, finished_at, findings FROM meta_integrity_checks
    WHERE check_id IN (SELECT max(check_id) FROM meta_integrity_checks GROUP BY kind)")
  complete <- DBI::dbGetQuery(con, "
    SELECT kind, max(finished_at) AS at FROM meta_integrity_checks
    WHERE state = 'complete' GROUP BY kind")
  older <- function(kind, days) {
    at <- complete$at[complete$kind == kind]
    length(at) == 0 || as.numeric(now) - as.numeric(
      as.POSIXct(at, "UTC", format = "%Y-%m-%dT%H:%M:%SZ")
    ) > days * 86400
  }
  list(
    last = last, quick_overdue = older("quick", 1) && older("full", 1),
    full_overdue = older("full", FULL_CHECK_DAYS), content_overdue = older(
      "content", FULL_CHECK_DAYS
    )
  )
}
