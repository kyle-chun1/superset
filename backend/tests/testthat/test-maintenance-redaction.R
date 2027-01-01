# Removing a field from history, after a new storage policy.

named_store <- function(env = parent.frame()) {
  store <- local_vault(env)
  save_list(store, 0, activityName = quoted("NAMEMARK one"), distance = "5000.5")
  normalize(store)
  save_list(store, 1, activityName = quoted("NAMEMARK two"), distance = "6000.5")
  save_detail(store, 2, activityName = quoted("NAMEMARK three"), summaryDTO.distance = "6000.5")
  normalize(store)
  store
}
NAME_FIELDS <- c("activity_list activityName", "activity_detail activityName")
redact_now <- function(store, rules) {
  redact_history(
    store$con, store$config, store$backup, repo_root, rules,
    preview_redaction(store$con, rules)$confirmation
  )
}

test_that("nothing is redacted without a new policy", {
  store <- named_store()
  expect_equal(nrow(revoked_fields(store$con, store$rules)), 0)
  expect_maintenance_error("redaction_none", preview_redaction(store$con, store$rules))
})

test_that("a revoked field disappears from all history, and everything else stays", {
  store <- named_store()
  old <- back_up(store)
  rules <- rules_without(NAME_FIELDS)
  numbers <- sql(store, "SELECT raw_revision_id, revision_number, change_cause, first_retrieved_at
                         FROM raw_record_revisions")
  preview <- preview_redaction(store$con, rules)
  expect_equal(preview$counts$fields, 2)
  expect_equal(preview$counts$revisions, 3)
  result <- redact_now(store, rules)
  expect_equal(result$cleanup, "complete")
  expect_length(left_in_files(store, "NAMEMARK"), 0)
  # No revision of the provider was added, and each one that changed says so.
  expect_equal(sql(store, "SELECT raw_revision_id, revision_number, change_cause, first_retrieved_at
                           FROM raw_record_revisions"), numbers)
  expect_equal(count_rows(store, "meta_redacted_revisions"), 3)
  expect_sound_raw_layer(store)
  expect_sound_canonical_layer(store)
  expect_equal(current(store)$distance_m, 6000.5)
  expect_true(is.na(current(store)$name))
  expect_equal(check_content(store$con, rules)$state, "complete")

  # An older policy cannot bring it back, also not in a restored database.
  expect_error(ingest(store, "activity_list", json_list(list_activity("9")), 5),
               class = "ingest_error")
  store$rules <- rules
  plan <- restore_plan(store, old$name)
  expect_equal(plan$directives, 1)
  activate_restore(store$config, plan$confirmation)
  store <- reopened(store)
  expect_length(left_in_files(store, "NAMEMARK"), 0)
  expect_equal(count_rows(store, "meta_redactions"), 2)
  expect_sound_raw_layer(store)
})

test_that("damaged history is not made to look sound", {
  store <- named_store()
  rules <- rules_without(NAME_FIELDS)
  tamper(store, "UPDATE raw_record_revisions SET payload = replace(payload, '5000.5', '5001.5')")
  before <- sql(store, "SELECT payload, payload_sha256 FROM raw_record_revisions")
  expect_error(preview_redaction(store$con, rules), class = "ingest_payload_damaged")
  expect_equal(sql(store, "SELECT payload, payload_sha256 FROM raw_record_revisions"), before)
  expect_equal(count_rows(store, "meta_deletions"), 0)
})

test_that("fields that something else depends on are refused", {
  for (field in c(
    "activity_list activityId", "activity_list startTimeGMT",
    "activity_detail timeZoneUnitDTO.timeZone",
    "activity_list activityType.typeKey", "activity_detail summaryDTO.duration"
  )) {
    store <- named_store()
    expect_maintenance_error(
      "redaction_unsupported", preview_redaction(store$con, rules_without(field))
    )
  }
})

# ---- Found by the independent review ---------------------------------------------------------

test_that("the values are also found where only the older dictionary knows the field", {
  store <- named_store()
  rules <- rules_without(NAME_FIELDS)
  used <- usable_metrics(rules$dictionary, "activity")
  expect_false("core_activities.name" %in% vapply(used, `[[`, "", "column"))
  result <- redact_now(store, rules)
  expect_gt(result$counts$versions, 0)
  expect_true(is.na(current(store)$name))
  expect_no_match(sql(store, "SELECT snapshot FROM core_observation_versions")$snapshot, "NAMEMARK")
  expect_length(left_in_files(store, "NAMEMARK"), 0)
  expect_equal(sum(unlist(check_content(store$con, rules)$findings)), 0)
  # Without the files of a dictionary that was used, nobody can say where the values are.
  other <- named_store()
  rules <- rules_without(NAME_FIELDS)
  unlink(file.path(rules$definitions_dir, "dictionary", "1"), recursive = TRUE)
  expect_maintenance_error("redaction_unsupported", preview_redaction(other$con, rules))
})

test_that("a value that only another source has stated stays, and one that both could have goes", {
  store <- local_vault()
  save_list(store, 0, id = "41", averageSpeed = "2.5")
  save_detail(store, 0, id = "42", summaryDTO.averageSpeed = "3.5")
  save_list(store, 0, id = "43", averageSpeed = "4.5")
  save_detail(store, 0, id = "43", summaryDTO.averageSpeed = "4.5")
  normalize(store)
  speeds <- function() {
    sql(store, "SELECT identity_key AS id, avg_speed_mps AS speed FROM core_activities
                JOIN core_observations USING (observation_id) ORDER BY 1")$speed
  }
  expect_equal(speeds(), c(2.5, 3.5, 4.5))
  rules <- rules_without("activity_list averageSpeed")
  redact_now(store, rules)
  expect_equal(speeds(), c(NA, 3.5, NA))
  expect_equal(sum(unlist(check_content(store$con, rules)$findings)), 0)
  # Interpreting everything again takes it from the source that is still allowed.
  normalize(store, rules)
  expect_equal(speeds(), c(NA, 3.5, 4.5))
  expect_equal(sum(unlist(check_content(store$con, rules)$findings)), 0)
})

test_that("nothing is noted while a damaged text could hide the value", {
  store <- named_store()
  tamper(store, "UPDATE raw_record_revisions SET payload = replace(payload, 'activityName',
                 'activityNamX') WHERE raw_revision_id = 1")
  expect_error(
    preview_redaction(store$con, rules_without(NAME_FIELDS)), class = "ingest_payload_damaged"
  )
  expect_equal(count_rows(store, "meta_deletions"), 0)
})

test_that("the key of a record without an identity says nothing about the removed value", {
  store <- local_vault()
  record <- function(name) json_object(activityName = quoted(name), distance = "5000.5")
  page <- json_list(record("NAMEMARK one"), record("NAMEMARK two"))
  ingest(store, "activity_list", page)
  keys <- function() sql(store, "SELECT identity_key FROM raw_records ORDER BY raw_record_id")[[1]]
  before <- keys()
  expect_length(before, 2)
  rules <- rules_without(NAME_FIELDS)
  redact_now(store, rules)
  after <- keys()
  expect_length(intersect(before, after), 0)
  # Both are the same now, so only one has the plain key. Reading the answer again adds nothing.
  expect_equal(after[2], paste0(after[1], ":2"))
  store$rules <- rules
  ingest(store, "activity_list", page, 1)
  expect_equal(keys(), after)
  expect_sound_raw_layer(store)
})
