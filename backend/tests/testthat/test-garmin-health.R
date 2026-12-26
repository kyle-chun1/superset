read_daily <- function(operation, answer, start = "2030-01-01", end = "2030-01-03") {
  server <- fake_garmin(list(answer))
  result <- garmin_daily(test_client(server, env = parent.frame()), operation, start, end)
  c(result, list(request = server$requests[[1]]))
}
values <- function(result, field) lapply(result$records, function(r) pick(r$payload, field))

test_that("each operation calls its documented route", {
  dates <- list(startDate = "2030-01-01", endDate = "2030-01-03")
  sleep <- read_daily("sleep_daily", respond(fixture("sleep_daily")))$request
  expect_equal(sleep$path, "/sleep-service/sleep/dailySleepSummariesByDate")
  expect_equal(sleep$query, dates)
  summary <- read_daily("daily_summary", respond(fixture("daily_summary")))$request
  expect_equal(summary$path, "/usersummary-service/v2/dailysummaries")
  expect_equal(summary$query, dates)
  hrv <- read_daily("hrv_daily", respond(fixture("hrv_daily")))$request
  expect_equal(hrv$path, "/hrv-service/hrv/daily/2030-01-01/2030-01-03")
  weight <- read_daily("weight", respond(fixture("weight")))$request
  expect_equal(weight$path, "/weight-service/weight/all/2030-01-01/2030-01-03")
  expect_equal(c(hrv$query, weight$query), list())
})

test_that("missing and null observations stay missing, and a real zero stays zero", {
  sleep <- read_daily("sleep_daily", respond(fixture("sleep_daily")))
  expect_equal(values(sleep, "sleepTimeSeconds"), list(27000L, NULL))
  expect_true("sleepTimeSeconds" %in% names(sleep$records[[2]]$payload))
  expect_false("deepSleepSeconds" %in% names(sleep$records[[2]]$payload))
  expect_equal(sleep$invalid, 0L)
  expect_equal(sleep$records[[2]]$source_record_id, NA_character_)

  summary <- read_daily("daily_summary", respond(fixture("daily_summary")))
  expect_equal(values(summary, "movement.steps.value"), list(10000L, 0L))
  expect_equal(values(summary, "heartRate.restingValue"), list(50L, NULL))

  # January 2 has no HRV. It is absent and not invented.
  hrv <- read_daily("hrv_daily", respond(fixture("hrv_daily")))
  dates <- vapply(hrv$records, function(r) r$source_date, "")
  expect_equal(dates, c("2030-01-01", "2030-01-03"))
})

test_that("several weights on one day are all kept, with their own times", {
  weight <- read_daily("weight", respond(fixture("weight")))
  expect_equal(values(weight, "weight"), list(70.5, 70.2))
  expect_equal(
    vapply(weight$records, function(r) r$source_timestamp_utc, ""),
    c("2030-01-01T12:00:00Z", "2030-01-01T23:00:00Z")
  )
  expect_equal(weight$records[[1]]$source_record_id, NA_character_)
})

test_that("no data is an empty result and a missing list is an error", {
  expect_length(read_daily("hrv_daily", respond("", 204))$records, 0)
  expect_length(read_daily("daily_summary", respond('{"data":[]}'))$records, 0)
  expect_garmin_error(read_daily("daily_summary", respond("{}")), "invalid_response")
  expect_garmin_error(read_daily("daily_summary", respond("[]")), "invalid_response")
  not_a_list <- respond('{"hrvSummaries":{"a":1}}')
  expect_garmin_error(read_daily("hrv_daily", not_a_list), "invalid_response")
  expect_garmin_error(read_daily("sleep_daily", respond('{"id":1}')), "invalid_response")
})

test_that("date ranges include both ends and stop at each limit", {
  start <- as.Date("2030-01-01")
  limits <- c(sleep_daily = 31, hrv_daily = 28, daily_summary = 365, weight = 364)
  for (operation in names(limits)) {
    days <- limits[[operation]]
    server <- fake_garmin(rep(list(respond("", 204)), 2))
    client <- test_client(server)
    garmin_daily(client, operation, start, start)
    garmin_daily(client, operation, start, start + days - 1)
    expect_garmin_error(garmin_daily(client, operation, start, start + days), "invalid_request")
    expect_garmin_error(garmin_daily(client, operation, start, start - 1), "invalid_request")
    expect_length(server$requests, 2)
  }
})
