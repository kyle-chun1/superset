# Downloads of original files, against a server on this machine.

file_server <- function(env = parent.frame()) {
  hits <- tempfile("hits-")
  file.create(hits)
  process <- processx::process$new(
    "node", c(testthat::test_path("fixtures", "raw-server.mjs"), hits,
              recording_files("ordinary.zip")),
    stdout = "|"
  )
  do.call(on.exit, list(bquote(.(process$kill)()), add = TRUE), envir = env)
  port <- character()
  while (length(port) == 0 && process$is_alive()) {
    process$poll_io(1000)
    port <- process$read_output_lines()
  }
  list(
    origin = paste0("http://127.0.0.1:", port[[1]]),
    hits = function() vapply(readLines(hits), jsonlite::fromJSON, "", USE.NAMES = FALSE)
  )
}

download <- function(server, path, max_bytes = 1e6, timeout = 10, env = parent.frame()) {
  stopifnot(startsWith(server$origin, "http://127.0.0.1:"))
  withr::local_options(httr2_mock = NULL)
  file <- file.path(local_dir(env), "download")
  file.create(file)
  request <- list(
    operation = "activity_file", method = "GET", path = path, query = list(),
    authorization = "Bearer SYNTHETIC", accept = "*/*", sink = file_sink(file), timeout = timeout
  )
  result <- tryCatch(
    garmin_send(request, origin = server$origin, max_bytes = max_bytes),
    garmin_error = identity
  )
  list(result = result, size = file.size(file), file = file)
}

test_that("a file is saved exactly as sent, with or without an announced size", {
  server <- file_server()
  expected <- unname(tools::md5sum(recording_files("ordinary.zip")))
  for (path in c("/valid", "/no-length")) {
    got <- download(server, path)
    expect_equal(got$result$status, 200L)
    expect_length(got$result$body, 0)
    expect_equal(unname(tools::md5sum(got$file)), expected)
  }
  # The transfer itself must not be compressed, because that could hide its real size.
  expect_match(server$hits()[[1]], "Accept-Encoding: identity", fixed = TRUE)
})

test_that("failed and oversized downloads leave nothing in the file", {
  server <- file_server()
  expected <- c(
    "/empty" = "invalid_response", "/announced-too-large" = "response_too_large",
    "/no-end" = "response_too_large", "/bad-length" = "invalid_response",
    "/cut-short" = "network_failure", "/reset" = "network_failure",
    "/packed" = "invalid_response", "/html" = "invalid_response"
  )
  for (path in names(expected)) {
    got <- download(server, path)
    expect_equal(got$result$category, expected[[path]], info = path)
    expect_equal(got$size, 0, info = path)
    expect_no_match(conditionMessage(got$result), "PRIVATE", info = path)
  }
  size <- file.size(recording_files("ordinary.zip"))
  expect_equal(download(server, "/no-length", max_bytes = size)$result$status, 200L)
  expect_equal(download(server, "/no-length", max_bytes = size - 1)$size, 0)
})

test_that("a transfer that stops moving ends at its time limit", {
  server <- file_server()
  started <- proc.time()[["elapsed"]]
  got <- download(server, "/stall", timeout = 1)
  expect_equal(got$result$category, "timeout")
  expect_equal(got$size, 0)
  expect_lt(proc.time()[["elapsed"]] - started, 5)
})

test_that("other answers are returned without reading them, and no redirect is followed", {
  server <- file_server()
  expected <- c(
    "/redirect" = 302L, "/unauthorized" = 401L, "/forbidden" = 403L, "/limited" = 429L,
    "/no-content" = 204L
  )
  for (path in names(expected)) {
    got <- download(server, path)
    expect_equal(got$result$status, expected[[path]])
    expect_length(got$result$body, 0)
    expect_equal(got$size, 0)
  }
  expect_length(server$hits(), length(expected))
})

test_that("the route is fixed and identifiers are never changed", {
  answer <- respond("", type = "application/zip")
  server <- fake_garmin(list(answer, answer))
  client <- test_client(server)
  # The second is above 2^53, where a double can no longer hold every whole number.
  for (id in c("7", "9007199254740993")) garmin_download_file(client, id, "unused")
  expect_equal(
    vapply(server$requests, function(r) r$path, ""),
    paste0("/download-service/files/activity/", c("7", "9007199254740993"))
  )
  expect_equal(unique(vapply(server$requests, function(r) r$method, "")), "GET")
})

test_that("anything but a plain identifier is refused before a request", {
  server <- fake_garmin()
  client <- test_client(server)
  invalid <- list(
    "", NA_character_, NULL, 123, 9007199254740993, character(), c("1", "2"), "0", "-1", "+1",
    "01", "1.0", "1e5", " 1", "1\n", "1/2", "../1", "1/../../x", "%2e%2e", "1?x=1", "1#x",
    "https://example.com/1", "//example.com", "1@example.com", "\u0661", strrep("1", 20)
  )
  for (id in invalid) {
    expect_garmin_error(garmin_download_file(client, id, "unused"), "invalid_request")
  }
  expect_length(server$requests, 0)
  expect_equal(server$exchanges, 0L)
})

test_that("a download is never repeated, unlike other requests", {
  for (failure in list(
    respond("", 401), respond("", 429), respond("", 503), garmin_error("timeout"),
    garmin_error("network_failure")
  )) {
    server <- fake_garmin(list(failure))
    expect_error(garmin_download_file(test_client(server), "1", "unused"), class = "garmin_error")
    expect_length(server$requests, 1)
    expect_equal(server$exchanges, 1L)
  }
})
