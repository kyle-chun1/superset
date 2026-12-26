page_1 <- respond(fixture("activities_page_1"))
page_2 <- respond(fixture("activities_page_2"))
empty <- respond("[]")
list_with <- function(answers, ..., time = fake_time()) {
  server <- fake_garmin(answers)
  result <- garmin_list_activities(
    test_client(server, time, env = parent.frame()), "2030-01-01", "2030-01-03", page_size = 2, ...
  )
  c(result, list(requests = server$requests))
}
ids <- function(result) vapply(result$records, function(r) r$source_record_id, "")
make_page <- function(...) {
  respond(jsonlite::toJSON(lapply(c(...), function(id) {
    list(activityId = id, startTimeLocal = "2030-01-01 07:00:00")
  }), auto_unbox = TRUE))
}

test_that("pages are read in order until an empty one, and repeats are counted", {
  result <- list_with(list(page_1, page_2, empty))
  expect_equal(ids(result), c("9007199254740993", "1002", "1003"))
  expect_true(result$complete)
  expect_equal(result$duplicates, 1L)
  expect_equal(result$invalid, 0L)

  expect_true(all(vapply(result$requests, function(r) r$method == "GET", TRUE)))
  expect_equal(
    unique(vapply(result$requests, function(r) r$path, "")),
    "/activitylist-service/activities/search/activities"
  )
  expect_equal(
    result$requests[[2]]$query,
    list(
      start = 2, limit = 2, startDate = "2030-01-01", endDate = "2030-01-03",
      sortOrder = "asc", excludeChildren = "true"
    )
  )
  expect_equal(vapply(result$requests, function(r) r$query$start, 0), c(0, 2, 4))
})

test_that("no activities is a complete, empty result", {
  for (nothing in list(empty, respond("", 204))) {
    result <- list_with(list(nothing))
    expect_true(result$complete)
    expect_length(result$records, 0)
  }
})

test_that("a short page is not taken as the end", {
  result <- list_with(list(make_page(1), make_page(2), empty))
  expect_equal(ids(result), c("1", "2"))
  expect_equal(vapply(result$requests, function(r) r$query$start, 0), c(0, 1, 2))
})

test_that("limits and repeated pages are reported as incomplete", {
  pages <- list_with(list(make_page(1, 2), make_page(3, 4)), max_pages = 2)
  expect_false(pages$complete)
  expect_equal(pages$stop_reason, "page_limit")

  capped <- list_with(list(make_page(1, 2), make_page(3, 4)), max_records = 3)
  expect_false(capped$complete)
  expect_equal(capped$stop_reason, "record_limit")
  expect_length(capped$records, 3)

  stuck <- list_with(list(make_page(1, 2), make_page(2, 1)))
  expect_false(stuck$complete)
  expect_equal(stuck$stop_reason, "no_progress")
  expect_length(stuck$requests, 2)
})

test_that("an interruption keeps what was read and says so", {
  limited <- respond("", 429, "Retry-After" = "9999")
  result <- list_with(list(page_1, limited))
  expect_false(result$complete)
  expect_equal(result$stop_reason, "interrupted")
  expect_equal(result$error$category, "rate_limited")
  expect_length(result$records, 2)

  expect_garmin_error(list_with(list(limited)), "rate_limited")

  time <- fake_time()
  recovered <- list_with(list(page_1, respond("", 429, "Retry-After" = "5"), empty), time = time)
  expect_true(recovered$complete)
  expect_equal(time$waits, 5)
})

test_that("order does not matter and an oversized page is refused", {
  expect_equal(ids(list_with(list(make_page(9, 3), make_page(7), empty))), c("9", "3", "7"))
  expect_garmin_error(list_with(list(make_page(1, 2, 3))), "invalid_response")
})

test_that("bad input is refused before any request", {
  server <- fake_garmin()
  client <- test_client(server)
  refused <- function(...) {
    expect_garmin_error(garmin_list_activities(client, ...), "invalid_request")
  }
  refused("2030-01-02", "2030-01-01")
  two <- c("2030-01-01", "2030-01-02")
  for (date in list("2030-02-30", "01/02/2030", "2030-1-1", NA, NULL, 5, two)) {
    refused(date, "2030-01-03")
  }
  for (size in list(0, 100, 1.5, "5", NA, -1)) refused("2030-01-01", "2030-01-01", page_size = size)
  refused("2030-01-01", "2030-01-01", max_pages = 101)
  for (id in list("abc", "-1", "0", "1/../2", 1.5, 2^60, "", NA, NULL, "12345678901234567890")) {
    expect_garmin_error(garmin_get_activity(client, id), "invalid_request")
  }
  expect_equal(server$exchanges, 0L)
})

test_that("one activity is read by its exact identifier", {
  server <- fake_garmin(rep(list(respond(fixture("activity_detail"))), 2))
  client <- test_client(server)
  record <- garmin_get_activity(client, "1002")
  expect_equal(server$requests[[1]]$path, "/activity-service/activity/1002")
  expect_equal(record$source_record_id, "1002")
  expect_equal(record$source_timestamp_utc, "2030-01-02T12:00:00Z")
  expect_equal(record$source_updated_at_utc, "2030-01-02T13:00:00Z")
  expect_equal(record$payload$timeZoneUnitDTO$timeZone, "Etc/GMT+5")
  expect_garmin_error(garmin_get_activity(client, "1003"), "invalid_response")
})

test_that("malformed bodies are refused", {
  latin1 <- respond()
  latin1$body <- as.raw(c(0x5b, 0x22, 0xe9, 0x22, 0x5d))
  bad <- list(
    respond(""), respond("[{"), respond('{"message":"x"}'), respond('"text"'), respond("null"),
    respond("[1, 2]"), respond("[]", type = "text/html"),
    respond("<html></html>", type = "text/html"), respond("[]", type = "application/jsonp"), latin1
  )
  # A top-level null is no data at all.
  for (answer in bad[-5]) expect_garmin_error(list_with(list(answer)), "invalid_response")
  expect_length(list_with(list(respond("[]", type = "application/json;charset=utf-8")))$records, 0)
})
