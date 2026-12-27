policy <- load_storage_policy(definitions_dir, "1")
filter_text <- function(operation, text) {
  result <- filter_record(parse_source_json(text), policy[[operation]])
  c(result, json = canonical_json(result$payload))
}

test_that("version 1 is exactly the list the owner approved", {
  document <- readLines(
    file.path(backend_root, "..", "docs", "database", "privacy-and-retention.md")
  )
  starts <- grep("^```paths ", document)
  expect_length(starts, 6)
  approved <- lapply(starts, function(start) {
    end <- start + which(document[-seq_len(start)] == "```")[1]
    parts <- strsplit(document[(start + 1):(end - 1)], " ")
    stats::setNames(vapply(parts, `[`, "", 2), vapply(parts, `[`, "", 1))
  })
  names(approved) <- sub("^`([a-z_]+)`.*$", "\\1", document[starts - 2])
  expect_equal(sum(lengths(approved)), 195)
  expect_setequal(names(policy), names(approved))
  expect_setequal(names(policy), names(RAW_OPERATIONS))
  for (operation in names(approved)) {
    fields <- policy[[operation]]$fields
    expect_equal(
      fields[order(names(fields))], approved[[operation]][order(names(approved[[operation]]))]
    )
  }
})

test_that("a definition that has processed data is not edited", {
  # Change these hashes only together with a new version folder.
  expect_equal(
    definitions_sha256(definitions_dir, "storage-policy/1"),
    "fe415ca5633728e05c5225236987b7d738edb42b79542df2f30fa4850dee1820"
  )
})

test_that("unlisted fields are dropped at every depth and only counted", {
  result <- filter_text("activity_detail", '{
    "activityId": 5, "secretTop": "x", "summaryDTO": {"distance": 1, "secret": {"deep": [1]}},
    "metadataDTO": {"sensors": [{"serialNumber": 9}], "fileFormat": {"formatKey": "fit", "y": 1}},
    "splitSummaries": [{"distance": 1}], "summaryDTO.duration": 7, "activityTypeDTO.typeKey": "x"
  }')
  expect_equal(result$json, paste0(
    '{"activityId":"5","metadataDTO":{"fileFormat":{"formatKey":"fit"}},',
    '"summaryDTO":{"distance":1}}'
  ))
  expect_equal(result$unlisted, 7)
  expect_equal(nrow(result$issues), 0)
})

test_that("null, absent and empty stay different", {
  expect_equal(
    filter_text(
      "daily_summary", '{"heartRate":null,"stress":{},"movement":{"steps":{"value":null}}}'
    )$json,
    '{"heartRate":null,"movement":{"steps":{"value":null}},"stress":{}}'
  )
})

test_that("a listed field with the wrong type keeps nothing of its content", {
  one <- function(operation, text) {
    result <- filter_text(operation, text)
    list(result$json, paste(result$issues$path, result$issues$code))
  }
  # An object, a list or a truth value where a number, text or an identifier belongs.
  for (value in c('{"deviceId":"PRIVATE"}', '["PRIVATE"]', "true")) {
    expect_equal(
      one("activity_list", sprintf('{"distance":%s}', value)), list("{}", "distance type")
    )
    expect_equal(
      one("activity_list", sprintf('{"activityName":%s}', value)), list("{}", "activityName type")
    )
    expect_equal(
      one("activity_list", sprintf('{"activityId":%s}', value)), list("{}", "activityId type")
    )
  }
  expect_equal(one("activity_list", '{"distance":"PRIVATE"}'), list("{}", "distance type"))
  expect_equal(one("activity_list", '{"activityName":5}'), list("{}", "activityName type"))
  expect_equal(one("activity_list", '{"activityType":"PRIVATE"}'), list("{}", "activityType type"))
  expect_equal(one("activity_list", '{"activityId":"PRIVATE"}'), list("{}", "activityId type"))
  expect_equal(
    one("daily_summary", '{"includesWellnessData":"true"}'), list("{}", "includesWellnessData type")
  )
  expect_equal(
    one("sleep_daily", '{"sleepStartTimestampGMT":[1]}'), list("{}", "sleepStartTimestampGMT type")
  )
  # The one repairable exception, and its limit.
  expect_equal(
    one("activity_list", '{"distance":"12.5"}'),
    list('{"distance":"12.5"}', "distance number_as_text")
  )
  long <- strrep("1", NUMBER_TEXT_CHARS + 1)
  expect_equal(
    one("activity_list", sprintf('{"distance":"%s"}', long)), list("{}", "distance type")
  )
  # Infinity, and text beyond the limit.
  expect_equal(one("activity_list", '{"distance":1e400}'), list("{}", "distance not_finite"))
  long <- strrep("x", JSON_LIMITS$text_chars + 1)
  expect_equal(
    one("activity_list", sprintf('{"description":"%s"}', long)), list("{}", "description too_long")
  )
})

test_that("a date or time field keeps a wrong date but no words", {
  kept <- function(value) {
    filter_text("daily_summary", sprintf('{"calendarDate":"%s"}', value))$json
  }
  expect_equal(kept("2030-02-30"), '{"calendarDate":"2030-02-30"}')
  expect_equal(kept("PRIVATE"), "{}")
  expect_equal(kept("2030-01-01 PRIVATE"), "{}")
  expect_equal(kept("40.712776, -74.005974"), "{}")
  expect_equal(kept("1893499200000"), '{"calendarDate":"1893499200000"}')
  listed <- unlist(lapply(unname(policy), function(p) names(p$fields)[p$fields == "text"]))
  expect_setequal(unique(sub("^.*[.]", "", grep(TIME_FIELDS, listed, value = TRUE))), c(
    "calendarDate", "startTimeLocal", "startTimeGMT", "endTimeGMT", "lastUpdateDate",
    "uploadedDate", "createTimeStamp", "startTimestampGmt", "startTimestampLocal",
    "endTimestampGmt", "endTimestampLocal"
  ))
})

test_that("identifiers are exact at any size and always text", {
  id <- function(text) filter_text("activity_list", sprintf('{"activityId":%s}', text))$json
  expect_equal(id("9007199254740993"), '{"activityId":"9007199254740993"}')
  expect_equal(id('"9007199254740993"'), '{"activityId":"9007199254740993"}')
  expect_equal(id("9223372036854775807"), '{"activityId":"9223372036854775807"}')
  expect_equal(id("12345"), '{"activityId":"12345"}')
  # Already rounded by the time they are numbers, so they are not identifiers.
  # 2^53 itself is among them, because its rounded neighbor looks the same.
  expect_equal(id("9007199254740991"), '{"activityId":"9007199254740991"}')
  lossy <- c("9007199254740992", "9007199254740993.0", strrep("9", 20), "1.5", "-5", "1e30")
  for (text in lossy) {
    expect_equal(id(text), "{}", info = text)
  }
})

test_that("invalid definitions are refused", {
  broken <- function(json) {
    dir <- file.path(local_dir(parent.frame()), "definitions")
    dir.create(file.path(dir, "storage-policy", "2", "garmin"), recursive = TRUE)
    writeLines(json, file.path(dir, "storage-policy", "2", "garmin", "weight.json"))
    expect_error(load_storage_policy(dir, "2"), class = "ingest_definition_invalid")
  }
  broken("not json")
  broken('{"fields":[{"paths":{"weight":"anything"}}]}')
  broken('{"fields":[{"paths":{"a[].b":"number"}}]}')
  broken('{"fields":[{"paths":{"a":"number"}},{"paths":{"a":"text"}}]}')
  broken('{"fields":[{"paths":{"a":"number","a.b":"number"}}]}')
  expect_error(load_storage_policy(definitions_dir, "3"), class = "ingest_definition_invalid")
  expect_error(load_storage_policy(definitions_dir, "../1"), class = "ingest_definition_invalid")
})
