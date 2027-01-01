normalize <- function(store, rules = store$rules) normalize_all(store$con, rules)

# The current row of one table, as a list.
current <- function(store, table = "core_activities") as.list(sql(store, "SELECT * FROM %s", table))
statuses <- function(store) {
  sql(store, "SELECT metric_key AS metric, status, reason_code AS reason
    FROM core_measurement_status ORDER BY metric_key")
}
versions <- function(store) {
  sql(store, "SELECT version_number AS n, cause, snapshot FROM core_observation_versions
    ORDER BY observation_version_id")
}
save_list <- function(store, minute, ..., id = "5") {
  ingest(store, "activity_list", json_list(list_activity(id, ...)), minute)
}
save_detail <- function(store, minute, ..., id = "5") {
  ingest(store, "activity_detail", detail_activity(id, ...), minute)
}

# What the schema alone cannot guarantee, checked with plain SQL.
expect_sound_canonical_layer <- function(store, deleted = FALSE) {
  none <- function(query) testthat::expect_equal(nrow(sql(store, query)), 0, info = query)
  expect_sound_raw_layer(store, deleted)
  none("SELECT * FROM core_observations WHERE current_version_id IS NULL")
  # The current version is the newest, and versions are numbered without gaps.
  none("SELECT observation_id FROM core_observations o
        JOIN core_observation_versions v USING (observation_id) GROUP BY observation_id
        HAVING max(version_number) <> count(*)
          OR max(observation_version_id) <> current_version_id")
  # Each observation has a row in the table of its domain.
  tables <- c(
    activity = "core_activities", daily_health = "core_daily_health",
    sleep = "core_sleep_sessions", body_measurement = "core_body_measurements"
  )
  for (domain in names(tables)) {
    none(sprintf("SELECT * FROM core_observations WHERE domain = '%s' AND observation_id NOT IN
      (SELECT observation_id FROM %s)", domain, tables[[domain]]))
  }
  none("SELECT * FROM core_running_activities JOIN core_activities USING (observation_id)
        WHERE activity_type <> 'running'")
  # Every version has a source, and only sources of the same thing.
  none("SELECT * FROM core_observation_versions WHERE observation_version_id NOT IN
          (SELECT observation_version_id FROM core_observation_lineage)")
  none("SELECT * FROM core_observation_lineage l
        JOIN core_observation_versions USING (observation_version_id)
        JOIN core_observations o USING (observation_id)
        JOIN raw_record_revisions v ON v.raw_revision_id = l.raw_revision_id
        JOIN raw_records r USING (raw_record_id)
        WHERE (o.source_id, o.domain, o.identity_key) <> (r.source_id, r.domain, r.identity_key)")
  # The current rows equal the newest snapshot, value by value.
  for (table in c(tables, "core_running_activities")) {
    rows <- sql(store, "SELECT t.*, v.snapshot FROM %s t
      JOIN core_observations USING (observation_id)
      JOIN core_observation_versions v ON observation_version_id = current_version_id", table)
    for (i in seq_len(nrow(rows))) {
      row <- as.list(rows[i, setdiff(names(rows), c("observation_id", "domain", "snapshot"))])
      row <- row[!is.na(row)]
      saved <- jsonlite::fromJSON(rows$snapshot[i], simplifyVector = FALSE)$values[[table]]
      testthat::expect_equal(row[order(names(row))], saved[order(names(saved))], info = table)
    }
  }
  # A status explains a value that is missing.
  explained <- sql(store, "SELECT o.observation_id, metric_key FROM core_measurement_status
    JOIN core_observations o USING (observation_id)")
  columns <- list()
  for (domain in names(tables)) {
    for (metric in usable_metrics(store$rules$dictionary, domain)) {
      columns[[metric$metric]] <- metric$column
    }
  }
  for (i in seq_len(nrow(explained))) {
    column <- strsplit(columns[[explained$metric_key[i]]], ".", fixed = TRUE)[[1]]
    value <- sql(
      store, "SELECT %s AS v FROM %s WHERE observation_id = %d",
      column[2], column[1], explained$observation_id[i]
    )$v
    testthat::expect_true(is.na(value), info = explained$metric_key[i])
  }
}
