get_request <- list(
  operation = "activity_list", method = "GET", path = "/a", query = list(),
  authorization = "Bearer SYNTHETIC", accept = "application/json"
)

run_transport <- function(answers, retry = TRUE, timeout = 30, request = get_request) {
  time <- fake_time()
  server <- fake_garmin(answers)
  send <- function(request) {
    time$timeouts <- c(time$timeouts, request$timeout)
    server$send(request)
  }
  transport <- garmin_transport(send, timeout, time$clock, time$sleep, function(n) 1)
  result <- tryCatch(transport(request, retry), garmin_error = identity)
  list(
    result = result, category = result$category, calls = length(server$requests),
    waits = time$waits, timeouts = time$timeouts
  )
}

ok <- respond("{}")

test_that("temporary failures are retried with growing waits", {
  for (failure in list(
    respond("", 502), respond("", 503), respond("", 504), respond("", 429),
    garmin_error("network_failure"), garmin_error("timeout")
  )) {
    run <- run_transport(list(failure, failure, ok))
    expect_equal(run$result$status, 200L)
    expect_equal(run$waits, c(1, 2))
  }
})

test_that("retries stop after three attempts", {
  run <- run_transport(rep(list(respond("", 503)), 5))
  expect_equal(run$category, "provider_unavailable")
  expect_equal(run$result$attempts, 3L)
  expect_equal(run$calls, 3L)
})

test_that("other failures are not retried", {
  expected <- c(
    "302" = "invalid_response", "400" = "invalid_request", "401" = "authentication_failed",
    "403" = "authorization_denied", "404" = "not_found", "418" = "invalid_response",
    "500" = "provider_unavailable"
  )
  for (status in names(expected)) {
    run <- run_transport(list(respond("", status)))
    expect_equal(run$category, expected[[status]])
    expect_equal(run$calls, 1L)
  }
  too_large <- run_transport(list(garmin_error("response_too_large")))
  expect_equal(too_large$calls, 1L)
  expect_equal(run_transport(list(respond("", 503)), retry = FALSE)$calls, 1L)
})

test_that("Retry-After is honored as seconds or as a date", {
  seconds <- run_transport(list(respond("", 429, "Retry-After" = "20"), ok))
  expect_equal(seconds$waits, 20)
  date <- run_transport(list(respond("", 503, "retry-after" = "Sat, 05 Jan 2030 00:00:30 GMT"), ok))
  expect_equal(date$waits, 30)
  past <- run_transport(list(respond("", 429, "Retry-After" = "Fri, 04 Jan 2030 00:00:00 GMT"), ok))
  expect_equal(past$waits, 0)
  for (value in c("soon", "-5", "1.5", "Sat, 99 Foo 2030 00:00:30 GMT")) {
    expect_equal(run_transport(list(respond("", 429, "Retry-After" = value), ok))$waits, 1)
  }
})

test_that("a wait beyond the time budget is reported and not slept through", {
  run <- run_transport(list(respond("", 429, "Retry-After" = "3600"), ok))
  expect_equal(run$category, "rate_limited")
  expect_equal(run$result$retry_after_seconds, 3600)
  expect_length(run$waits, 0)
  expect_equal(run$calls, 1L)
})

test_that("the last attempt only gets the time that is left", {
  run <- run_transport(list(respond("", 429, "Retry-After" = "80"), ok), timeout = 30)
  expect_equal(run$timeouts, c(30, 10))
})

# ---- The real HTTP code, against a server on this machine ------------------------

local_server <- function(env = parent.frame()) {
  port <- httpuv::randomPort()
  hits <- tempfile("hits-")
  process <- callr::r_bg(function(port, hits) {
    answer <- function(req) {
      path <- req$PATH_INFO
      cat(path, "\n", file = hits, append = TRUE, sep = "")
      json <- list("Content-Type" = "application/json")
      if (path == "/slow") Sys.sleep(3)
      if (path == "/redirect") {
        json$Location <- paste0("http://127.0.0.1:", port, "/target")
        return(list(status = 302L, headers = json, body = ""))
      }
      if (path == "/large") {
        return(list(status = 200L, headers = json, body = strrep("x", 300000)))
      }
      echo <- list(
        method = req$REQUEST_METHOD, query = req$QUERY_STRING, accept = req$HTTP_ACCEPT,
        authorization = req$HTTP_AUTHORIZATION, body = rawToChar(req$rook.input$read())
      )
      list(status = 200L, headers = json, body = jsonlite::toJSON(echo, auto_unbox = TRUE))
    }
    httpuv::startServer("127.0.0.1", port, list(call = answer))
    repeat httpuv::service(50)
  }, list(port = port, hits = hits))
  do.call(on.exit, list(bquote(.(process$kill)()), add = TRUE), envir = env)

  origin <- paste0("http://127.0.0.1:", port)
  for (i in 1:100) {
    ready <- tryCatch(
      {
        close(suppressWarnings(socketConnection("127.0.0.1", port, timeout = 1)))
        TRUE
      },
      error = function(e) FALSE
    )
    if (ready) break
    Sys.sleep(0.05)
  }
  list(origin = origin, hits = function() readLines(hits))
}

local_request <- function(server, path, ..., max_bytes = GARMIN_MAX_BYTES) {
  stopifnot(startsWith(server$origin, "http://127.0.0.1:"))
  withr::local_options(httr2_mock = NULL)
  request <- utils::modifyList(c(get_request, timeout = 10), list(path = path, ...))
  garmin_send(request, origin = server$origin, max_bytes = max_bytes)
}

test_that("real requests carry the right method, query and headers", {
  server <- local_server()
  got <- local_request(server, "/echo", query = list(start = 0, startDate = "2030-01-01"))
  echo <- parse_garmin_json(got, "activity_list")
  expect_equal(echo$method, "GET")
  expect_match(echo$query, "start=0&startDate=2030-01-01", fixed = TRUE)
  expect_equal(echo$authorization, "Bearer SYNTHETIC")
  expect_equal(echo$accept, "application/json")

  posted <- local_request(
    server, "/echo", method = "POST", authorization = "ApiKey SYNTHETIC", accept = "*/*"
  )
  echo <- parse_garmin_json(posted, "token_exchange")
  expect_equal(echo$method, "POST")
  expect_equal(echo$authorization, "ApiKey SYNTHETIC")
  expect_equal(echo$body, "")
})

test_that("redirects are not followed, so no credential is forwarded", {
  server <- local_server()
  expect_equal(local_request(server, "/redirect")$status, 302L)
  expect_equal(server$hits(), "/redirect")
})

test_that("oversized, slow and refused connections are classified", {
  server <- local_server()
  expect_garmin_error(
    local_request(server, "/large", max_bytes = 100000), "response_too_large"
  )
  expect_garmin_error(local_request(server, "/slow", timeout = 0.5), "timeout")
  closed <- list(origin = paste0("http://127.0.0.1:", httpuv::randomPort()))
  error <- expect_garmin_error(local_request(closed, "/echo"), "network_failure")
  expect_null(error$parent)
  # The whole address, because the output also has memory addresses such as 0x127f389b0.
  shown <- utils::capture.output(utils::str(unclass(error)))
  expect_no_match(shown, "SYNTHETIC|127[.]0[.]0[.]1")
})

test_that("a response that stalls halfway ends as a timeout", {
  port <- httpuv::randomPort()
  process <- callr::r_bg(function(port) {
    listener <- serverSocket(port)
    repeat {
      # The readiness probe below also connects, so keep accepting.
      peer <- socketAccept(listener, blocking = TRUE, open = "r+b", timeout = 10)
      head <- "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 1000\r\n\r\n[1,"
      try(writeBin(charToRaw(head), peer), silent = TRUE)
      try(flush(peer), silent = TRUE)
      assign(paste0("peer", as.numeric(Sys.time())), peer)
    }
  }, list(port = port))
  on.exit(process$kill())
  Sys.sleep(1)
  server <- list(origin = paste0("http://127.0.0.1:", port))
  expect_garmin_error(local_request(server, "/stall", timeout = 1), "timeout")
})

test_that("production requests go to Garmin over HTTPS only, and tests cannot send them", {
  sent <- NULL
  withr::local_options(httr2_mock = function(req) {
    sent <<- req
    stop("blocked")
  })
  request <- c(get_request, timeout = 5)
  expect_garmin_error(garmin_send(request), "network_failure")
  expect_equal(sent$url, "https://personal.connectapi.garmin.com/a")
  expect_true(sent$options$ssl_verifypeer)
  expect_equal(sent$options$ssl_verifyhost, 2L)
  expect_false(sent$options$followlocation)
  expect_equal(sent$options$timeout_ms, 5000)
  expect_no_match(paste(utils::capture.output(print(sent)), collapse = " "), "SYNTHETIC")
})

test_that("a path cannot change the destination", {
  for (path in c(
    "//evil.example/a", "@evil.example", ".evil.example/", "/a/../b", "/a?x=1", "/a#b", "/a b", ""
  )) {
    request <- utils::modifyList(c(get_request, timeout = 5), list(path = path))
    expect_garmin_error(garmin_send(request), "internal_integration_error")
  }
})

test_that("the suite blocks outgoing requests by default", {
  expect_error(httr2::req_perform(httr2::request("https://example.invalid")), "blocked in tests")
})
