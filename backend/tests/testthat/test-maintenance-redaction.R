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
