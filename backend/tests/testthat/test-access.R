# Who may talk to the API. The first tests use the handlers, the last one a real server with real
# sockets, because a client library would not send what is refused here.

counting_api <- function(hosts = allowed_hosts()) {
  seen <- new.env()
  seen$reads <- 0
  seen$api <- build_api(function() {
    seen$reads <- seen$reads + 1
    TRUE
  }, hosts = hosts, access = OWNER)
  seen$ask <- function(...) send_request(seen$api, "GET", "/api/v1/health", ...)
  seen
}

test_that("the addresses of this computer are accepted, with the ports of Superset", {
  s <- counting_api(allowed_hosts(c(8123L, 5999L)))
  for (host in c("127.0.0.1:8123", "localhost:8123", "LOCALHOST:8123", "[::1]:8123",
                 "127.0.0.1:5999", "localhost:5999")) {
    expect_equal(s$ask(host)$status, 200, info = host)
  }
  expect_equal(s$ask("127.0.0.1:5999", HTTP_ORIGIN = "http://127.0.0.1:5999")$status, 200)
  expect_equal(s$ask("127.0.0.1:5999", HTTP_SEC_FETCH_SITE = "same-origin")$status, 200)
})

test_that("any other host is refused before anything is read", {
  s <- counting_api()
  hosts <- list(
    "example.com", "example.com:8000", "127.0.0.1", "127.0.0.1:80", "127.0.0.1:8001",
    "localhost.example.com:8000", "127.0.0.1.example.com:8000", "127.0.0.2:8000", "0.0.0.0:8000",
    "localhost.:8000", "user@127.0.0.1:8000", "127.0.0.1:8000:8000", "127.0.0.1:08000",
    "127.0.0.1:8000, example.com", "127.0.0.1:8000,127.0.0.1:8000", " 127.0.0.1:8000", "", "::1",
    "[::1]", "2130706433:8000", "0x7f.1:8000", NA_character_, NULL,
    c("127.0.0.1:8000", "127.0.0.1:8000")
  )
  for (host in hosts) {
    answer <- s$ask(host)
    expect_equal(answer$status, 403, info = paste(host, collapse = "|"))
    expect_equal(answer$json$error$code, "forbidden")
  }
  expect_equal(s$reads, 0)
})

test_that("requests of other web pages are refused, and no answer allows another origin", {
  s <- counting_api()
  for (origin in c("http://example.com", "https://127.0.0.1:8000", "http://127.0.0.1",
                   "http://127.0.0.1:9000", "null", "", "http://127.0.0.1:8000/",
                   "http://127.0.0.1:8000, http://example.com", "file://")) {
    expect_equal(s$ask(HTTP_ORIGIN = origin)$status, 403, info = origin)
  }
  for (site in c("cross-site", "same-site", "")) {
    expect_equal(s$ask(HTTP_SEC_FETCH_SITE = site)$status, 403, info = site)
  }
  preflight <- send_request(
    s$api, "OPTIONS", "/api/v1/health", HTTP_ORIGIN = "http://example.com",
    HTTP_ACCESS_CONTROL_REQUEST_METHOD = "GET"
  )
  expect_equal(preflight$status, 403)
  expect_equal(s$reads, 0)
  # Without an Origin, as a browser does for its own pages and as other programs do.
  answers <- list(s$ask(), s$ask(HTTP_ORIGIN = "http://localhost:5173"), preflight)
  for (answer in answers) {
    expect_no_match(tolower(names(answer$headers)), "access-control")
  }
  expect_equal(s$reads, 2)
})

test_that("what a proxy claims is not believed, in either direction", {
  s <- counting_api()
  claims <- list(
    HTTP_X_FORWARDED_HOST = "127.0.0.1:8000", HTTP_X_FORWARDED_FOR = "127.0.0.1",
    HTTP_FORWARDED = "host=127.0.0.1:8000", HTTP_X_ORIGINAL_HOST = "127.0.0.1:8000"
  )
  expect_equal(do.call(s$ask, c("example.com", claims))$status, 403)
  claims[] <- "example.com"
  expect_equal(do.call(s$ask, c("127.0.0.1:8000", claims))$status, 200)
})

test_that("a real server refuses raw requests with a wrong, missing or second host", {
  port <- httpuv::randomPort()
  server <- callr::r_bg(function(root, port) {
    setwd(root)
    source("R/load.R")
    load_backend(".")
    api <- build_api(function() TRUE, hosts = allowed_hosts(port))
    plumber::pr_run(api, host = "127.0.0.1", port = port, quiet = TRUE, docs = FALSE)
  }, list(root = backend_root, port = port))
  withr::defer(server$kill())
  raw_status <- function(...) {
    con <- socketConnection("127.0.0.1", port, blocking = TRUE, open = "r+b", timeout = 5)
    on.exit(close(con))
    writeBin(charToRaw(paste0(paste(
      c("GET /api/v1/health HTTP/1.1", ..., "Connection: close"), collapse = "\r\n"
    ), "\r\n\r\n")), con)
    as.integer(sub("^HTTP/1.1 ([0-9]+).*", "\\1", readLines(con, 1, warn = FALSE)))
  }
  right <- sprintf("Host: 127.0.0.1:%d", port)
  for (attempt in 1:100) {
    ready <- tryCatch(suppressWarnings(raw_status(right)), error = function(e) NULL)
    if (length(ready) == 1) break
    Sys.sleep(0.1)
  }
  expect_equal(raw_status(right), 200)
  # A page of another site whose name now points to this computer.
  expect_equal(raw_status(sprintf("Host: rebound.example:%d", port)), 403)
  refused <- function(...) expect_true(raw_status(...) %in% c(400, 403))
  refused(right, "Host: rebound.example")
  refused("Host: rebound.example", right)
  refused(right, right)
  refused("X-Nothing: 1")
  refused("Host:")
  expect_equal(raw_status(right, "Origin: http://rebound.example"), 403)
  expect_equal(raw_status(right), 200)
})
