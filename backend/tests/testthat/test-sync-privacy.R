# Gate 9: what must not be kept or shown is searched for everywhere: in each table, in the bytes
# of the database files, in the log, in the temporary folders and in what the API and the command
# give out. The invented provider puts markers into fields, bodies and files.

MARKERS <- c("PRIVATE-MARKER", "48.123456", "Bearer", FAKE_KEY, "eyJ", "SYNTHETIC-HEADER")

expect_no_marker <- function(text, where) {
  for (marker in MARKERS) {
    testthat::expect_false(any(grepl(marker, text, fixed = TRUE, useBytes = TRUE)),
                           info = paste(marker, "in", where))
  }
}

test_that("G9.3 to G9.5, G9.7 and G9.8 no marker is stored, logged or shown", {
  s <- local_sync(settings = list())
  s$provider$add(
    invented_activity(1, "2030-06-14 12:00:00"),
    invented_activity(2, "2030-06-13 12:00:00", refuse = "PRIVATE-MARKER-code"),
    invented_activity(3, "2030-06-12 12:00:00", file = FALSE),
    invented_activity(4, "2030-06-11 12:00:00", file_start = SYNC_NOW)
  )
  s$provider$days$daily_summary <- "2030-06-14"
  s$provider$answer <- function(request, number) {
    if (request$operation == "sleep_daily") {
      respond("PRIVATE-MARKER in the body", 403L, `x-private` = "SYNTHETIC-HEADER")
    } else if (request$operation == "hrv_daily") {
      respond('{"message":"PRIVATE-MARKER"}', 503L, `set-cookie` = "SYNTHETIC-HEADER")
    } else if (request$operation == "weight") {
      respond("PRIVATE-MARKER, not JSON")
    }
  }
  log <- capture_messages(for (i in 1:3) {
    s$run()
    s$time$pass(DAY)
  })
  printed <- capture.output(print(sync_state(s)))
  expect_gt(length(log), 2)
  expect_no_marker(log, "the log")
  expect_no_marker(printed, "the status")

  for (table in table_names(s$con)) {
    content <- sql(s, "SELECT * FROM %s", table)
    # Blocks are compressed, so they are searched after that is undone.
    if (table == "raw_sample_blocks") content$content <- vapply(content$content, block_content, "")
    expect_no_marker(unlist(lapply(content, as.character)), table)
  }
  # Also what was deleted or overwritten in the file.
  for (file in list.files(dirname(s$path), full.names = TRUE, recursive = TRUE)) {
    bytes <- readBin(file, "raw", file.size(file))
    for (marker in MARKERS) {
      expect_length(grepRaw(marker, bytes, fixed = TRUE), 0)
    }
  }
  # The original files are gone in every case.
  expect_equal(workspaces_in(s$base), character())
  expect_equal(count_rows(s, "core_activity_recordings"), 1)
  expect_equal(file.mode(s$path), as.octmode("600"))
  expect_equal(file.mode(paste0(s$path, ".sync-lock")), as.octmode("600"))
})

test_that("G9.4 the queue and the requests hold codes, dates and identifiers of activities only", {
  s <- local_sync(settings = list())
  add_story(s)
  s$run()
  columns <- function(table) names(sql(s, "SELECT * FROM %s LIMIT 0", table))
  expect_no_match(columns("sync_requests"), "url|path|query|header|body|token|key")
  expect_no_match(columns("sync_runs"), "message|error|host|user")
  codes <- unlist(sql(s, "SELECT DISTINCT outcome FROM sync_requests"))
  expect_equal(unname(codes), "ok")
  keys <- sql(
    s, "SELECT DISTINCT identity_key AS k FROM sync_work WHERE identity_key IS NOT NULL"
  )$k
  expect_equal(keys, "id:1")
  # The evidence about a recording.
  evidence <- sql(s, "SELECT evidence FROM core_recording_checks")$evidence
  expect_no_match(evidence, "2030|running|SYNTHETIC")
})

test_that("G9.1 and G9.2 without the invented network nothing is sent", {
  s <- local_sync(settings = list())
  asked <- 0
  local_mocked_bindings(
    req_perform_connection = function(...) {
      asked <<- asked + 1 # nolint: assignment_linter.
      stop("The network must not be used")
    }, .package = "httr2"
  )
  s$run()
  expect_equal(asked, 0)
  # The real transport takes one fixed address, and no setting changes it.
  expect_equal(GARMIN_ORIGIN, "https://personal.connectapi.garmin.com")
  settings <- readLines(file.path(backend_root, "R", "sync", "settings.R"))
  expect_no_match(settings, "https?://|base_url|proxy")
  # A client without the integration being switched on is refused before anything else.
  expect_error(
    sync_client(list(problem = "disabled"), "..")(identity, s$time$clock), class = "garmin_error"
  )
})

test_that("G9.6 an observation that the owner deletes in the meantime stays away", {
  s <- local_sync(settings = list())
  s$provider$add(invented_activity(1, "2030-06-14 12:00:00"))
  s$provider$answer <- function(request, number) {
    if (request$operation == "activity_file") suppress(s, "activity", "id:1", 1)
    NULL
  }
  s$run()
  expect_equal(count_rows(s, "raw_sample_blocks"), 0)
  expect_equal(count_rows(s, "core_activity_recordings"), 0)
  expect_equal(work_table(s, "kind = 'recording'")$state, "cancelled")
  expect_equal(workspaces_in(s$base), character())
})

test_that("G9.9 records of operation go after 30 days, and what is needed stays", {
  s <- local_sync()
  add_story(s)
  s$provider$add(invented_activity(2, "2030-06-13 12:00:00", file = FALSE))
  s$run()
  content <- sync_content(s)
  requests <- nrow(requests_table(s))
  s$time$pass(29 * DAY)
  s$own(identity)
  expect_equal(nrow(requests_table(s)), requests)
  expect_gt(nrow(work_table(s, "state = 'completed'")), 0)
  s$time$pass(1.1 * DAY)
  s$own(identity)
  expect_equal(nrow(requests_table(s)), 0)
  expect_equal(nrow(work_table(s, "state = 'completed'")), 0)
  # What has failed stays, because it still says something. So does everything else.
  expect_equal(work_table(s)$reason, "not_found")
  expect_equal(sync_content(s), content)
  # The attempts of the last day would stay in any case, because limits depend on them.
  expect_gt(SYNC_LOG_DAYS, 1)
  # And the next execution does not begin from the start.
  before <- s$provider$count("activity_detail")
  s$run("incremental")
  expect_equal(s$provider$count("activity_detail"), before)
})
