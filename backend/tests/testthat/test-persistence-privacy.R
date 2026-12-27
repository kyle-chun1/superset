# Everything forbidden carries one marker and everything allowed another, so that a
# search through the bytes on disk shows both that nothing leaked and that the
# search works.
FORBIDDEN <- "FORBIDDENMARKER"
ALLOWED <- "ALLOWEDMARKER"
bad <- quoted(FORBIDDEN)
good <- quoted(ALLOWED)

bytes_contain <- function(path, marker) {
  bytes <- readBin(path, "raw", file.size(path))
  length(grepRaw(marker, bytes, fixed = TRUE)) > 0
}

poisoned_pages <- function() {
  deep <- sprintf('{"a":{"b":[{"c":%s}]},"%s":1}', bad, FORBIDDEN)
  list(
    activity_list = json_list(
      list_activity("1", activityName = good, unknown = bad, nested = deep, startLatitude = "1.5",
                    locationName = bad, ownerFullName = bad, comments = deep, deviceId = bad),
      # Wrong types in permitted places.
      list_activity(
        "2", activityName = deep, distance = bad, activityType = bad, description = json_list(bad)
      ),
      list_activity("3", activityName = sprintf('%s,"activityName":%s', bad, bad)),
      list_activity(bad, activityName = good), bad, json_list(bad), deep,
      list_activity("4", startTimeLocal = json_list(bad), endTimeGMT = json_list(bad))
    ),
    activity_detail = detail_activity(
      "1", metadataDTO.sensors = json_list(
        deep
      ), metadataDTO.userInfoDto = deep, userProfileId = bad,
      summaryDTO.startLatitude = bad, summaryDTO.distance = deep, splitSummaries = json_list(deep),
      timeZoneUnitDTO.unitKey = bad, activityUUID = deep
    ),
    daily_summary = sprintf('{"data":%s,"userProfilePk":%s}', json_list(
      daily_day(
        uuid = good, bodyBattery.activityEvents = json_list(deep), hydration = deep, spo2 = deep
      ),
      daily_day("2030-01-02", source = deep, heartRate = json_list(bad), stress.avgLevel = bad),
      daily_day(FORBIDDEN)
    ), bad),
    sleep_daily = json_list(json_object(
      calendarDate = quoted("2030-01-01"), userNote = bad, sleepScores = deep, kidSleepNote = bad
    )),
    hrv_daily = sprintf(
      '{"hrvSummaries":[{"calendarDate":"2030-01-01","status":%s,"feedback":%s}]}', good, bad
    ),
    weight = sprintf(
      '[{"calendarDate":"2030-01-01","timestampGMT":1893499200000,"sourceType":%s}]', bad
    )
  )
}
broken_pages <- c(
  paste0("{", bad), sprintf("[%s] %s", bad, FORBIDDEN), sprintf('{"%s\\u0000":1}', FORBIDDEN),
  sprintf('{"other":[%s]}', bad), sprintf('{"data":[],"data":[%s]}', bad),
  paste0(strrep("[", 50), bad, strrep("]", 50))
)

test_that("unauthorized content never reaches a file, a log or an error", {
  withr::local_envvar(TMPDIR = "", SQLITE_TMPDIR = "")
  store <- local_store()
  temporary <- list.files(tempdir(), recursive = TRUE)
  output <- utils::capture.output(type = "output", {
    messages <- testthat::capture_messages({
      pages <- poisoned_pages()
      for (operation in names(pages)) ingest(store, operation, pages[[operation]])
      batch <- start_batch(store$con, store$source_id, "daily_summary")
      errors <- vapply(broken_pages, function(page) {
        tryCatch(ingest_page(store$con, store$rules, batch, page, at(1)), error = function(e) {
          paste(
            c(conditionMessage(e), deparse(unclass(e)), deparse(conditionCall(e))), collapse = " "
          )
        })
      }, "", USE.NAMES = FALSE)
      finish_batch(store$con, batch, "failed", "invalid_input")
    })
  })
  expect_length(grep(FORBIDDEN, c(output, messages, errors)), 0)
  expect_true(all(vapply(errors, nzchar, TRUE)))

  # While the WAL file still holds the pages, and after they are in the database.
  wal <- paste0(store$path, "-wal")
  expect_true(bytes_contain(wal, ALLOWED))
  expect_false(bytes_contain(wal, FORBIDDEN))
  DBI::dbGetQuery(store$con, "PRAGMA wal_checkpoint(TRUNCATE)")
  expect_true(bytes_contain(store$path, ALLOWED))
  expect_false(bytes_contain(store$path, FORBIDDEN))
  expect_false(bytes_contain(store$path, "1.5,\"start"))
  copy <- copy_before_migration(store$con)
  expect_true(bytes_contain(copy, ALLOWED))
  expect_false(bytes_contain(copy, FORBIDDEN))
  new_files <- setdiff(list.files(tempdir(), recursive = TRUE), temporary)
  for (file in file.path(tempdir(), new_files)) {
    expect_false(bytes_contain(file, FORBIDDEN), info = file)
  }

  # Every text column of every table, and only known paths and codes in issues.
  for (table in table_names(store$con)) {
    rows <- vapply(DBI::dbReadTable(store$con, table), function(x) paste(x, collapse = " "), "")
    expect_no_match(rows, FORBIDDEN, info = table)
  }
  paths <- unlist(lapply(store$rules$policy, function(p) c(names(p$fields), p$parents)))
  expect_true(
    all(
      sql(store, "SELECT DISTINCT field_path AS p FROM raw_validation_issues")$p %in% c("", paths)
    )
  )
  expect_gt(sql(store, "SELECT sum(unlisted_fields) AS n FROM meta_ingestion_batches")$n, 20)
  quarantined <- sql(
    store, "SELECT count(*) AS n FROM raw_validations WHERE outcome = 'quarantined'"
  )$n
  expect_gte(quarantined, 5)
  expect_sound_raw_layer(store)
})

test_that("a database error does not repeat what was being saved", {
  store <- local_store()
  run_sql(store, "CREATE TRIGGER t BEFORE INSERT ON raw_record_revisions
    BEGIN SELECT raise(ABORT, 'FORBIDDENMARKER'); END")
  batch <- start_batch(store$con, store$source_id, "activity_list")
  error <- expect_error(
    ingest_page(
      store$con, store$rules, batch, json_list(list_activity("1", activityName = bad)), at(0)
    ),
    class = "ingest_database_failure"
  )
  expect_no_match(paste(deparse(unclass(error)), collapse = ""), FORBIDDEN)
  expect_equal(count_rows(store, "raw_records"), 0)
})
