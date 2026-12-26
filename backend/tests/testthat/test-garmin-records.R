record_from <- function(json, operation = "sleep_daily", range = NULL) {
  garmin_record(
    jsonlite::parse_json(json, bigint_as_char = TRUE), operation,
    list(clock = function() START), range
  )
}

test_that("a record keeps its source, identity and separate times", {
  payload <- jsonlite::parse_json(fixture("activities_page_1"), bigint_as_char = TRUE)[[1]]
  range <- list(start = "2030-01-01", end = "2030-01-03")
  record <- garmin_record(payload, "activity_list", list(clock = function() START), range)
  expect_equal(record$source, "garmin")
  expect_equal(record$source_record_id, "9007199254740993")
  expect_equal(record$retrieved_at_utc, "2030-01-05T00:00:00Z")
  expect_equal(record$source_timestamp_utc, "2030-01-01T12:00:00Z")
  expect_equal(record$source_date, "2030-01-01")
  expect_equal(record$source_updated_at_utc, NA_character_)
  expect_equal(record$schema_reference, "garmin-personal-api/1.0.0#SummarizedActivityDTO")
  expect_equal(record$provenance$requested_range, range)
  expect_equal(record$validation_status, "valid")
  expect_equal(record$payload$distance, 5000)
  expect_equal(record$payload$undocumentedFutureField$nested, list(1L, 2L))
})

test_that("the local date is kept when the UTC date differs", {
  payload <- jsonlite::parse_json(fixture("activities_page_2"))[[2]]
  record <- garmin_record(
    payload, "activity_list", list(clock = function() START),
    list(start = "2030-01-03", end = "2030-01-03")
  )
  expect_equal(record$source_date, "2030-01-03")
  expect_equal(record$source_timestamp_utc, "2030-01-04T04:30:00Z")
  expect_equal(record$validation_status, "valid")
})

test_that("positions and identities are removed at every depth, and listed", {
  for (name in c("activities_page_1", "activity_detail")) {
    payload <- jsonlite::parse_json(fixture(name), bigint_as_char = TRUE)
    operation <- if (name == "activity_detail") "activity_detail" else "activity_list"
    if (operation == "activity_list") payload <- payload[[1]]
    record <- garmin_record(payload, operation, list(clock = function() START))
    text <- jsonlite::toJSON(record$payload, auto_unbox = TRUE, null = "null")
    expect_no_match(text, "titude|PLACE|PERSON|COMMENTER|olyline|owner|userProfile")
    expect_true(all(c("startLatitude", "locationName") %in% record$provenance$withheld_fields))
  }
  # Every location or identity field in the operations that Garmin documents.
  documented <- c(
    "startLatitude", "startLongitude", "endLatitude", "endLongitude", "hasPolyline",
    "locationName", "ownerId", "ownerDisplayName", "ownerFullName", "ownerProfileImageUrlSmall",
    "activityLikeDisplayNames", "activityLikeFullNames", "activityLikeProfileImageUrls",
    "activityLikeAuthors", "comments", "userInfoDto", "userProfileId", "userProfilePk",
    "userProfilePK", "activityImages", "videoUrl"
  )
  expect_true(all(grepl(GARMIN_WITHHELD, documented, ignore.case = TRUE)))
  kept <- c("activityId", "distance", "averageHR", "timeZone", "sleepScores", "lapCount")
  expect_false(any(grepl(GARMIN_WITHHELD, kept, ignore.case = TRUE)))
})

test_that("invalid records are kept and marked, without their values in the issues", {
  issues <- function(...) record_from(...)$issues
  expect_equal(issues('{"id": 1}'), "missing:calendarDate")
  expect_equal(issues('{"calendarDate": null}'), "missing:calendarDate")
  expect_equal(issues('{"calendarDate": "2030-02-31"}'), "type:calendarDate")
  bad_values <- c('"27000"', "-1", "true", "[]", "[1]", "{}", "1234567890123456789")
  for (value in bad_values) {
    json <- sprintf('{"calendarDate": "2030-01-01", "sleepTimeSeconds": %s}', value)
    expect_equal(issues(json), "type:sleepTimeSeconds")
  }
  expect_equal(issues('{"calendarDate": "2030-01-01", "sleepScores": 5}'), "type:sleepScores")

  record <- record_from('{"calendarDate": "2030-01-01", "sleepTimeSeconds": "27000"}')
  expect_equal(record$validation_status, "invalid")
  expect_equal(record$payload$sleepTimeSeconds, "27000")

  outside <- record_from(
    '{"calendarDate": "2030-01-09"}', range = list(start = "2030-01-01", end = "2030-01-02")
  )
  expect_equal(outside$issues, "outside_requested_range")
})

test_that("one bad record does not hide the others", {
  body <- '[{"calendarDate": "2030-01-01"}, {"calendarDate": 5}, {"calendarDate": "2030-01-02"}]'
  client <- test_client(fake_garmin(list(respond(body))))
  result <- garmin_daily(client, "sleep_daily", "2030-01-01", "2030-01-02")
  expect_length(result$records, 3)
  expect_equal(result$invalid, 1L)
})

test_that("identifiers are exact text or missing", {
  expect_equal(garmin_id(100000), "100000")
  expect_equal(garmin_id(2^53 - 1), "9007199254740991")
  expect_equal(garmin_id("9223372036854775807"), "9223372036854775807")
  for (bad in list(2^53, 1.5, -1, NaN, NA, "1e5", "", NULL, TRUE, c("1", "2"))) {
    expect_equal(garmin_id(bad), NA_character_)
  }
})

test_that("times without a clear meaning are not interpreted", {
  expect_equal(garmin_time("2030-01-01 07:00:00"), "2030-01-01T07:00:00")
  expect_equal(garmin_time("2030-01-01T07:00:00.123"), "2030-01-01T07:00:00")
  for (bad in list("2030-01-01T07:00:00Z", "2030-01-01T25:00:00", "7am", 1893499200000, NULL)) {
    expect_equal(garmin_time(bad), NA_character_)
  }
  record <- record_from('{"calendarDate": "2030-01-01", "sleepStartTimestampGMT": 1893499200000}')
  expect_equal(record$source_timestamp_utc, NA_character_)
})

test_that("the live check reports structure and never values", {
  answers <- list(
    respond(fixture("activities_page_1")), respond("[]"),
    function(request) {
      expect_match(request$path, "/9007199254740993$")
      respond(sub("1002", "9007199254740993", fixture("activity_detail")))
    },
    respond(fixture("sleep_daily")), respond("", 204), respond("", 403), respond(fixture("weight"))
  )
  server <- fake_garmin(answers)
  report <- garmin_capability_check(test_client(server), "2030-01-03")
  expect_equal(vapply(report, function(r) r$operation, ""), names(GARMIN_OPERATIONS))
  expect_equal(
    vapply(report, function(r) r$outcome, ""),
    c("ok", "ok", "ok", "ok", "authorization_denied", "ok")
  )
  text <- jsonlite::toJSON(report, auto_unbox = TRUE)
  expect_match(text, "summaryDTO.averageHR", fixed = TRUE)
  expect_match(text, '"startLatitude"', fixed = TRUE)
  expect_no_match(text, "SYNTHETIC|2030|1002|9007199|70\\.5|27000|Etc/|BALANCED|5000")

  odd <- describe_fields(list("2030-01-01" = list(secret = 1), ok = NULL))
  expect_equal(odd, list("(masked).secret" = "numeric", ok = "null"))
})

test_that("the live check stops at the first credential or rate problem", {
  server <- fake_garmin(list(respond("", 429, "Retry-After" = "9999")))
  report <- garmin_capability_check(test_client(server), "2030-01-03")
  expect_length(report, 1)
  expect_equal(report[[1]]$outcome, "rate_limited")
})
