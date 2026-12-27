revisions <- function(store) {
  sql(store, "SELECT identity_key, revision_number AS n, change_cause AS cause, arrival,
      json_extract(payload, '$.distance') AS distance,
      v.raw_revision_id IS r.current_revision_id AS current
    FROM raw_records r JOIN raw_record_revisions v USING (raw_record_id)
    ORDER BY v.raw_revision_id")
}
issues_of <- function(store) {
  found <- sql(store, "SELECT identity_key, outcome, field_path, issue_code
    FROM raw_records JOIN raw_record_revisions v USING (raw_record_id)
    JOIN raw_validations USING (raw_revision_id)
    LEFT JOIN raw_validation_issues USING (raw_validation_id)
    ORDER BY v.raw_revision_id, field_path, issue_code")
  found$identity_key <- sub("^unresolved:.*$", "unresolved", found$identity_key)
  found
}
runs <- function(...) json_list(list_activity(...))

test_that("A, A, B, A gives one record, three revisions and four retrievals", {
  store <- local_store()
  distances <- c("1", "1.0", "2", "1")
  counts <- lapply(
    1:4, function(i) ingest(store, "activity_list", runs(distance = distances[i]), i)
  )
  expect_equal(vapply(counts, `[[`, 1L, "revisions_added"), c(1, 0, 1, 1))
  expect_equal(vapply(counts, `[[`, 1L, "records_unchanged"), c(0, 1, 0, 0))
  found <- revisions(store)
  expect_equal(found$identity_key, rep("id:9007199254740993", 3))
  expect_equal(found$n, 1:3)
  expect_equal(found$distance, c(1, 2, 1))
  expect_equal(found$cause, c("initial", "provider", "provider"))
  expect_equal(found$current, c(0, 0, 1))
  expect_equal(count_rows(store, "raw_records"), 1)
  seen <- sql(
    store, "SELECT raw_revision_id, retrieved_at_utc AS at FROM raw_retrievals ORDER BY 2"
  )
  expect_equal(seen$raw_revision_id, c(1, 1, 2, 3))
  expect_equal(seen$at, at(1:4))
  expect_sound_raw_layer(store)
})

test_that("a page that arrives late adds history and never becomes current", {
  store <- local_store()
  ingest(store, "activity_list", runs(distance = "1"), 10)
  ingest(store, "activity_list", runs(distance = "2"), 20)
  # New content, read before the current one.
  ingest(store, "activity_list", runs(distance = "3"), 15)
  # Known content adds only a retrieval.
  expect_equal(ingest(store, "activity_list", runs(distance = "1"), 5)$records_unchanged, 1)
  found <- revisions(store)
  expect_equal(found$distance, 1:3)
  expect_equal(found$arrival, c("in_order", "in_order", "late"))
  expect_equal(found$current, c(0, 1, 0))
  # Later reading continues from the current revision, not from the late one.
  expect_equal(ingest(store, "activity_list", runs(distance = "2"), 30)$records_unchanged, 1)
  ingest(store, "activity_list", runs(distance = "3"), 31)
  expect_equal(revisions(store)$current, c(0, 0, 0, 1))
  expect_sound_raw_layer(store)
})

test_that("the current revision is protected up to its latest sighting", {
  store <- local_store()
  ingest(store, "activity_list", runs(distance = "1"), 10)
  ingest(store, "activity_list", runs(distance = "1"), 30)
  ingest(store, "activity_list", runs(distance = "2"), 20)
  expect_equal(revisions(store)$arrival, c("in_order", "late"))
  expect_equal(revisions(store)$current, c(1, 0))
})

test_that("a second sighting in one batch protects the current revision too", {
  store <- local_store()
  batch <- start_batch(store$con, store$source_id, "activity_list")
  for (minute in c(0, 10)) {
    ingest_page(store$con, store$rules, batch, runs(distance = "1"), at(minute))
  }
  finish_batch(store$con, batch, "complete")
  expect_equal(sql(store, "SELECT retrieved_at_utc AS t FROM raw_retrievals")$t, at(10))
  ingest(store, "activity_list", runs(distance = "2"), 5)
  expect_equal(revisions(store)$arrival, c("in_order", "late"))
  expect_equal(revisions(store)$current, c(1, 0))
  expect_sound_raw_layer(store)
})

test_that("a provider's own update time is evidence and does not decide", {
  store <- local_store()
  detail <- function(time, distance) {
    detail_activity(metadataDTO.lastUpdateDate = quoted(time), summaryDTO.distance = distance)
  }
  ingest(store, "activity_detail", detail("2030-01-03T10:00:00.5", "1"), 1)
  ingest(store, "activity_detail", detail("2030-01-02T10:00:00.0", "2"), 2)
  times <- sql(store, "SELECT source_updated_at_utc AS t FROM raw_record_revisions")$t
  expect_equal(times, c("2030-01-03T10:00:00Z", "2030-01-02T10:00:00Z"))
  expect_equal(revisions(store)$current, c(0, 1))
  found <- issues_of(store)
  expect_equal(found$issue_code, c(NA, "provider_time_regressed"))
  # A notice, not a defect.
  expect_equal(found$outcome, c("valid", "valid"))
  # A page that was read earlier is older for that reason alone.
  ingest(store, "activity_detail", detail("2030-01-01T10:00:00.0", "3"), 0)
  expect_true(is.na(issues_of(store)$issue_code[3]))
})

test_that("identity separates sources, operations and equal content", {
  store <- local_store()
  other <- store
  other$source_id <- ensure_source(store$con, "garmin-2")
  ingest(store, "activity_list", json_list(list_activity("5"), list_activity("6")))
  ingest(store, "activity_detail", detail_activity("5"))
  ingest(other, "activity_list", runs("5"))
  records <- sql(store, "SELECT source_id, operation, domain, identity_key FROM raw_records")
  expect_equal(nrow(records), 4)
  expect_equal(unique(records$domain), "activity")
  expect_equal(sum(records$identity_key == "id:5"), 3)
  # Neighbors above 2^53, which a double cannot tell apart.
  ingest(
    store, "activity_list",
    json_list(list_activity("9007199254740995"), list_activity("9007199254740996")), 1
  )
  ids <- sql(store, "SELECT identity_key AS k FROM raw_records WHERE identity_key GLOB 'id:9*'")$k
  expect_setequal(ids, c("id:9007199254740995", "id:9007199254740996"))
})

test_that("each operation uses its approved key", {
  store <- local_store()
  ingest(store, "daily_summary", daily_page(daily_day(uuid = quoted("SYNTHETIC-1"))))
  # A new uuid is a changed record of the same day, not another day.
  ingest(store, "daily_summary", daily_page(daily_day(uuid = quoted("SYNTHETIC-2"))), 1)
  ingest(
    store, "sleep_daily", json_list(json_object(id = "7", calendarDate = quoted("2030-01-01")))
  )
  ingest(store, "hrv_daily", '{"hrvSummaries":[{"calendarDate":"2030-01-01"}]}')
  ingest(
    store, "weight", '[{"calendarDate":"2030-01-01","timestampGMT":1893499200000,"weight":70}]'
  )
  records <- sql(store, "SELECT domain, identity_key FROM raw_records ORDER BY domain")
  expect_equal(records$domain, c("body_measurement", "daily_health", "hrv_daily", "sleep"))
  expect_equal(records$identity_key, c("time:1893499200000", rep("date:2030-01-01", 3)))
  references <- sql(store, "SELECT DISTINCT schema_reference AS r FROM raw_record_revisions")$r
  expect_true("garmin-personal-api/1.0.0#DateWeightDTO" %in% references)
})

test_that("records without a usable identity are quarantined under no real key", {
  store <- local_store()
  bad_activities <- c(
    '{"startTimeLocal":"2030-01-01 07:00:00","distance":1}', runs("null"), runs('"abc"'), runs("0"),
    runs("99999999999999999999"), "5", '"text"', "null", "[]"
  )
  bad_activities <- sub("^\\[(.+)\\]$", "\\1", bad_activities)
  ingest(store, "activity_list", json_list(bad_activities))
  bad_days <- vapply(
    c("2030-02-30", "2030-02-29", "2030-1-1", "2030/01/01", "2030-01-01T00:00:00", ""), daily_day,
    ""
  )
  ingest(store, "daily_summary", daily_page(bad_days, "{}"))
  ingest(store, "weight", '[{"calendarDate":"2030-01-01","weight":70},
    {"calendarDate":"2030-01-01","weight":71,"timestampGMT":1.5},
    {"calendarDate":"2030-01-01","weight":72,"timestampGMT":"1893499200000"}]')
  found <- issues_of(store)
  expect_true(all(found$identity_key == "unresolved"))
  expect_true(all(found$outcome == "quarantined"))
  expect_sound_raw_layer(store)
  # The same bad answer again adds nothing but a retrieval.
  before <- count_rows(store, "raw_record_revisions")
  ingest(store, "daily_summary", daily_page(bad_days, "{}"), 5)
  expect_equal(count_rows(store, "raw_record_revisions"), before)
})

test_that("two different records with one key leave the known record untouched", {
  store <- local_store()
  ingest(store, "activity_list", runs("5", distance = "1"))
  counts <- ingest(store, "activity_list", json_list(
    list_activity("5", distance = "2"), list_activity("5", distance = "3"), list_activity("6")
  ), 1)
  expect_equal(counts$revisions_added, 3)
  expect_equal(counts$records_quarantined, 2)
  known <- revisions(store)
  expect_equal(known$distance[known$identity_key == "id:5"], 1)
  expect_equal(sum(grepl("^unresolved:", known$identity_key)), 2)
  conflict <- issues_of(store)
  expect_equal(sum(conflict$issue_code %in% "identity_conflict"), 2)
})

test_that("an exact repeat within one answer or batch is saved once", {
  store <- local_store()
  counts <- ingest(store, "activity_list", json_list(list_activity("5"), list_activity("5")))
  expect_equal(counts$records_received, 2)
  expect_equal(counts$revisions_added, 1)

  # A client that does not know whether its page was saved sends it again.
  batch <- start_batch(store$con, store$source_id, "activity_list")
  page <- json_list(list_activity("7"), list_activity("8"))
  ingest_page(store$con, store$rules, batch, page, at(2))
  again <- ingest_page(store$con, store$rules, batch, page, at(3))
  expect_equal(again$revisions_added + again$records_unchanged, 0)
  expect_equal(count_rows(store, "raw_records"), 3)
  expect_equal(count_rows(store, "raw_record_revisions"), 3)
  finish_batch(store$con, batch, "complete")
  expect_sound_raw_layer(store)
})

test_that("one bad field leaves the rest of the record usable", {
  store <- local_store()
  ingest(store, "activity_list", json_list(
    list_activity("1", duration = "-5", averageHR = '"abc"', maxHR = '"150"', calories = "1e400"),
    list_activity("2", endTimeGMT = quoted("2030-01-01 25:00:00")),
    list_activity("3", startTimeLocal = quoted("2030-01-01")),
    list_activity("4", startTimeLocal = "null"),
    # Unusual but possible, and below sea level.
    list_activity("5", distance = "250000", duration = "0", minElevation = "-400")
  ))
  expect_equal(issues_of(store), data.frame(
    identity_key = paste0("id:", c(1, 1, 1, 1, 2, 3, 4, 5)),
    outcome = c(rep("partial", 5), "quarantined", "quarantined", "valid"),
    field_path = c(
      "averageHR", "calories", "duration", "maxHR", "endTimeGMT", "startTimeLocal",
      "startTimeLocal", NA
    ),
    issue_code = c(
      "type", "not_finite", "negative", "number_as_text", "time", "time", "missing", NA
    )
  ))
  payload <- sql(store, "SELECT payload AS p FROM raw_record_revisions")$p[1]
  expect_match(payload, '"distance":5000.5', fixed = TRUE)
  expect_match(payload, '"maxHR":"150"', fixed = TRUE)
  expect_no_match(payload, "averageHR|calories|abc")
})

test_that("a UTC time may end with Z, and a local time may not", {
  store <- local_store()
  ingest(store, "activity_list", json_list(
    list_activity("1", startTimeGMT = quoted("2030-01-01T12:00:00Z")),
    list_activity("2", startTimeLocal = quoted("2030-01-01T07:00:00Z"))
  ))
  expect_equal(issues_of(store)$outcome, c("valid", "quarantined"))
})

test_that("a damaged structure keeps only the identity", {
  store <- local_store()
  deep <- paste0(strrep('{"a":', 13), "1", strrep("}", 13))
  wide <- sprintf("[%s]", paste(rep("1", 2000), collapse = ","))
  big <- do.call(list_activity, c("4", stats::setNames(
    rep(list(quoted(strrep("\u20ac", 10000))), 3), c("activityName", "description", "manufacturer")
  )))
  ingest(store, "activity_list", json_list(
    list_activity("1", activityName = '"PRIVATE","activityName":"x"'),
    list_activity("2", other = deep), list_activity("3", other = wide), big,
    list_activity("5", activityName = '"PRIVATE","activityId":6')
  ))
  found <- sql(store, "SELECT identity_key AS k, payload
    FROM raw_records JOIN raw_record_revisions USING (raw_record_id)")
  expect_equal(found$k[1:4], paste0("id:", 1:4))
  expect_equal(found$payload, c(sprintf('{"activityId":"%d"}', 1:4), "{}"))
  codes <- issues_of(store)
  expect_equal(
    codes$issue_code[codes$field_path == ""],
    c("repeated_names", "too_deep", "too_large", "too_large", "repeated_names")
  )
  expect_true(all(codes$outcome == "quarantined"))
})

test_that("different records without anything to keep stay apart", {
  store <- local_store()
  page <- '[{"activityId":1.5,"activityId":2},"x"]'
  for (minute in 1:4) ingest(store, "activity_list", page, minute)
  expect_equal(count_rows(store, "raw_records"), 2)
  expect_equal(count_rows(store, "raw_record_revisions"), 2)
  expect_equal(count_rows(store, "raw_retrievals"), 8)
  expect_sound_raw_layer(store)
})

test_that("a dropped value is not confused with an absent one", {
  store <- local_store()
  ingest(store, "activity_list", runs(averageHR = "{}"), 1)
  ingest(store, "activity_list", runs(), 2)
  ingest(store, "activity_list", runs(), 3)
  ingest(store, "activity_list", runs(averageHR = "{}"), 4)
  hashes <- sql(store, "SELECT payload_sha256 AS h FROM raw_record_revisions")$h
  expect_length(hashes, 3)
  expect_length(unique(hashes), 1)
  expect_equal(issues_of(store)$outcome, c("partial", "valid", "partial"))
})

# ---- Changed rules ---------------------------------------------------------------

# Policy 2 is version 1 without the activity name, or with one more field.
changed_policy <- function(edit, env = parent.frame()) {
  dir <- local_dir(env)
  file.copy(definitions_dir, dir, recursive = TRUE)
  dir <- file.path(dir, "definitions")
  root <- file.path(dir, "storage-policy")
  dir.create(file.path(root, "2"))
  file.copy(file.path(root, "1", "garmin"), file.path(root, "2"), recursive = TRUE)
  file <- file.path(root, "2", "garmin", "activity_list.json")
  writeLines(edit(readLines(file)), file)
  dir
}

test_that("a change of rules is told apart from a change by the provider", {
  narrower <- changed_policy(function(lines) lines[!grepl('"activityName"', lines)])
  wider <- changed_policy(
    function(lines) sub('"distance": "number"', '"distance": "number", "extra": "number"', lines)
  )
  for (dir in c(narrower, wider)) {
    store <- local_store(rules = load_rules(dir))
    page <- function(distance) {
      runs(activityName = quoted("SYNTHETIC"), extra = "1", distance = distance)
    }
    ingest(store, "activity_list", page("1"), 1)
    ingest(store, "activity_list", page("1"), 2, rules = load_rules(dir, "2"))
    ingest(store, "activity_list", page("1"), 3, rules = load_rules(dir, "2"))
    ingest(store, "activity_list", page("2"), 4)
    expect_equal(revisions(store)$cause, c("initial", "policy", "provider"))
    expect_equal(count_rows(store, "meta_pipeline_versions"), 2)
  }

  # Without the old definition nobody can tell.
  store <- local_store(rules = load_rules(narrower))
  ingest(store, "activity_list", runs(activityName = quoted("SYNTHETIC")), 1)
  newer <- load_rules(narrower, "2")
  unlink(file.path(narrower, "storage-policy", "1"), recursive = TRUE)
  ingest(store, "activity_list", runs(activityName = quoted("SYNTHETIC")), 2, rules = newer)
  expect_equal(revisions(store)$cause, c("initial", "undetermined"))
})

test_that("a change of serialization alone is recognized", {
  store <- local_store()
  ingest(store, "activity_list", runs(), 1)
  newer <- store$rules
  newer$versions$serialization <- "superset-json/test"
  ingest(store, "activity_list", runs(), 2, rules = newer)
  ingest(store, "activity_list", runs(distance = "9"), 3)
  expect_equal(revisions(store)$cause, c("initial", "serialization", "provider"))
})

test_that("an edited definition is refused under its old version", {
  dir <- changed_policy(identity)
  store <- local_store(rules = load_rules(dir))
  ingest(store, "activity_list", runs())
  file <- file.path(dir, "storage-policy", "1", "garmin", "weight.json")
  writeLines(sub("number", "text", readLines(file)), file)
  batch <- start_batch(store$con, store$source_id, "activity_list")
  expect_error(
    ingest_page(
      store$con, load_rules(dir), batch, runs(), at(1)
    ), class = "ingest_definition_changed"
  )
  expect_equal(count_rows(store, "raw_retrievals"), 1)
})

test_that("a new combination does not hide an edited version", {
  dir <- changed_policy(identity)
  store <- local_store(rules = load_rules(dir))
  ingest(store, "activity_list", runs())
  edited <- function(file) {
    before <- readLines(file)
    writeLines(sub('"number"', '"text"', before), file)
    batch <- start_batch(store$con, store$source_id, "activity_list")
    # Version 2 of the policy is new, and shares the dictionary with the first one.
    expect_error(
      ingest_page(store$con, load_rules(dir, "2"), batch, runs(), at(1)),
      class = "ingest_definition_changed"
    )
    writeLines(before, file)
    ingest_page(store$con, store$rules, batch, runs(), at(1))
    finish_batch(store$con, batch, "complete")
  }
  edited(file.path(dir, "storage-policy", "1", "garmin", "weight.json"))
  edited(file.path(dir, "dictionary", "1", "sleep.json"))
  expect_equal(count_rows(store, "meta_pipeline_versions"), 1)
  ingest(store, "activity_list", runs(), 2, rules = load_rules(dir, "2"))
  expect_equal(count_rows(store, "meta_pipeline_versions"), 2)
})

test_that("new validation rules add results and keep the old ones", {
  store <- local_store()
  ingest(store, "activity_list", json_list(
    list_activity("1", duration = "-5", averageHR = "{}"), list_activity("2")
  ))
  before <- sql(store, "SELECT * FROM raw_validations")
  newer <- store$rules
  newer$versions$validation <- "garmin-validation/test"
  newer$validate <- function(...) {
    result <- validate_record(...)
    result$issues <- result$issues[result$issues$code != "negative", ]
    result
  }
  expect_equal(revalidate_revisions(store$con, newer), 2)
  expect_equal(revalidate_revisions(store$con, newer), 0)
  after <- sql(store, "SELECT * FROM raw_validations")
  expect_equal(after[1:2, ], before)
  # What the filter dropped cannot be seen in the payload, so it is carried over.
  codes <- sql(
    store,
    "SELECT raw_validation_id AS v, issue_code AS code FROM raw_validation_issues ORDER BY 1, 2"
  )
  expect_equal(codes, data.frame(v = c(1L, 1L, 3L), code = c("negative", "type", "type")))
  # The same rules on the same revision give the same result.
  carried <- issue("averageHR", "type")
  payload <- parse_source_json(sql(store, "SELECT payload AS p FROM raw_record_revisions")$p[1])
  first <- validate_record(payload, "activity_list", carried)
  expect_equal(validate_record(payload, "activity_list", carried), first)
  expect_equal(first$outcome, "partial")
})

# ---- Batches ---------------------------------------------------------------------

test_that("a batch moves from running to exactly one final state", {
  store <- local_store()
  con <- store$con
  state <- function(id) {
    sql(store, "SELECT state FROM meta_ingestion_batches WHERE batch_id = %d", id)$state
  }
  start <- function() start_batch(con, store$source_id, "weight", "2030-01-01", "2030-01-31")

  for (final in c("complete", "failed", "cancelled")) {
    batch <- start()
    expect_error(start(), class = "ingest_batch_already_running")
    # Nothing was read, so it is not complete either.
    if (final == "complete") {
      expect_error(finish_batch(con, batch, final), class = "ingest_invalid_argument")
      ingest_page(con, store$rules, batch, "[]", at(0))
      expect_error(finish_batch(con, batch, final, "timeout"), class = "ingest_invalid_argument")
    }
    reason <- if (final == "complete") NA_character_ else "timeout"
    finish_batch(con, batch, final, reason)
    expect_equal(state(batch), final)
    for (again in c("complete", "partial", "failed", "cancelled")) {
      expect_error(finish_batch(con, batch, again, "timeout"), class = "ingest_batch_not_running")
    }
    expect_error(
      ingest_page(con, store$rules, batch, "[]", at(0)), class = "ingest_batch_not_running"
    )
    expect_equal(state(batch), final)
  }

  batch <- start()
  # Nothing was saved yet, so it is not partial.
  expect_error(finish_batch(con, batch, "partial", "timeout"), class = "ingest_invalid_argument")
  ingest_page(con, store$rules, batch, "[]", at(0))
  expect_error(finish_batch(con, batch, "failed", "timeout"), class = "ingest_invalid_argument")
  refused <- list(
    c("partial", "PRIVATE text"), c("partial", NA), c("running", "timeout"),
    c("interrupted", "restart")
  )
  for (change in refused) {
    expect_error(finish_batch(con, batch, change[1], change[2]), class = "ingest_invalid_argument")
  }
  finish_batch(con, batch, "partial", "timeout")
  expect_equal(state(batch), "partial")

  open <- start()
  expect_equal(interrupt_batches(con), 1)
  expect_equal(state(open), "interrupted")
  expect_equal(interrupt_batches(con), 0)
  expect_error(start_batch(con, store$source_id, "unknown"), class = "ingest_invalid_argument")
  expect_error(
    start_batch(
      con, store$source_id, "weight", "2030-02-01", "2030-01-01"
    ), class = "ingest_database_failure"
  )
})

test_that("an empty answer completes and deletes nothing", {
  store <- local_store()
  ingest(store, "activity_list", runs())
  before <- sql(store, "SELECT * FROM raw_record_revisions")
  for (empty in list("[]", NULL)) {
    counts <- ingest(store, "activity_list", empty, 1)
    expect_equal(counts$records_received, 0)
  }
  expect_equal(sql(store, "SELECT * FROM raw_record_revisions"), before)
  batches <- sql(store, "SELECT state, pages_committed AS pages FROM meta_ingestion_batches")
  expect_equal(batches, data.frame(state = rep("complete", 3), pages = rep(1L, 3)))
})

test_that("counts agree with the rows that were saved", {
  store <- local_store()
  suppress(store, "activity", "id:3")
  ingest(store, "activity_list", runs("1"))
  batch <- start_batch(store$con, store$source_id, "activity_list")
  ingest_page(store$con, store$rules, batch, json_list(
    list_activity("1"), list_activity("2"), list_activity("2"), list_activity("3"), "{}"
  ), at(1))
  ingest_page(store$con, store$rules, batch, runs("4", secret = "1", another = "{}"), at(2))
  finish_batch(store$con, batch, "complete")
  row <- sql(store, "SELECT * FROM meta_ingestion_batches WHERE batch_id = %d", batch)
  expected <- c(
    pages_committed = 2, records_received = 6, records_unchanged = 1, revisions_added = 3,
    records_quarantined = 1, records_suppressed = 1, unlisted_fields = 2
  )
  expect_equal(unlist(row[names(expected)]), expected)
  expect_sound_raw_layer(store)
})

test_that("a page is refused as a whole when it is not a valid answer", {
  store <- local_store()
  batch <- start_batch(store$con, store$source_id, "daily_summary")
  for (text in c("PRIVATE", "[]", '{"other":[]}', '{"data":{}}', '{"data":[],"data":[]}', "5")) {
    expect_error(
      ingest_page(store$con, store$rules, batch, text, at(0)), class = "ingest_invalid_input"
    )
  }
  times <- list(
    "2030-01-01", "2030-01-01T00:00:00", "2030-02-30T00:00:00Z", "2030-01-01T24:00:00Z", NA, 5
  )
  for (time in times) {
    expect_error(
      ingest_page(store$con, store$rules, batch, "{}", time), class = "ingest_invalid_argument"
    )
  }
  expect_equal(sql(store, "SELECT pages_committed AS n FROM meta_ingestion_batches")$n, 0)
})

# ---- Suppression -----------------------------------------------------------------

test_that("a suppressed record leaves no trace in any operation until it is allowed again", {
  store <- local_store()
  other <- store
  other$source_id <- ensure_source(store$con, "garmin-2")
  suppress(store, "activity", "id:5")
  suppress(store, "daily_health", "date:2030-01-01")
  marker <- quoted("SUPPRESSED-MARKER")
  counts <- ingest(
    store, "activity_list", json_list(list_activity("5", activityName = marker), list_activity("6"))
  )
  expect_equal(c(counts$records_suppressed, counts$revisions_added), c(1, 1))
  ingest(store, "activity_detail", detail_activity("5", activityName = marker))
  ingest(store, "daily_summary", daily_page(daily_day(source = marker), daily_day("2030-01-02")))
  # Two contradicting versions, and a damaged one, are still the suppressed record.
  counts <- ingest(store, "activity_list", json_list(
    list_activity(
      "5", activityName = marker
    ), list_activity("5", activityName = quoted("SUPPRESSED-MARKER 2"))
  ), 1)
  expect_equal(counts$records_suppressed, 2)
  counts <- ingest(
    store, "activity_list", runs("5", activityName = '"SUPPRESSED-MARKER","activityName":1'), 2
  )
  expect_equal(counts$records_suppressed, 1)

  keys <- sql(store, "SELECT identity_key AS k FROM raw_records")$k
  expect_setequal(keys, c("id:6", "date:2030-01-02"))
  expect_equal(
    sql(
      store, "SELECT count(*) AS n FROM raw_record_revisions WHERE payload LIKE '%%SUPPRESSED%%'"
    )$n,
    0
  )
  # Another domain's equal key, and another source, are not affected.
  ingest(store, "sleep_daily", json_list(json_object(calendarDate = quoted("2030-01-01"))))
  ingest(other, "activity_list", runs("5"))
  expect_equal(count_rows(store, "raw_records"), 4)
  # The trace itself holds an identity and nothing else.
  expect_named(
    sql(store, "SELECT * FROM meta_deletion_suppressions"),
    c("source_id", "domain", "identity_key", "deletion_id")
  )

  run_sql(store, "DELETE FROM meta_deletion_suppressions WHERE identity_key = 'id:5'")
  expect_equal(ingest(store, "activity_list", runs("5"), 3)$revisions_added, 1)
  expect_sound_raw_layer(store)
})
