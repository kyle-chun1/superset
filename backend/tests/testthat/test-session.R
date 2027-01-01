# Who may read more than whether the application works, and what the log says about a request.

SENSITIVE <- c("/api/v1/sync/status", "/api/v1/integrations/garmin/status")

guarded_api <- function(access = OWNER) {
  seen <- new.env()
  seen$reads <- 0
  answer <- function() {
    seen$reads <- seen$reads + 1
    list(state = "SECRETMARK")
  }
  seen$api <- build_api(function() TRUE, answer, answer, access = access)
  seen$ask <- function(path = SENSITIVE[1], ..., method = "GET") {
    send_request(seen$api, method, path, ..., signed_in = FALSE)
  }
  seen
}
cookie <- function(value = OWNER$session) paste0(SESSION_COOKIE, "=", value)
bearer <- function(value = OWNER$key) paste("Bearer", value)

test_that("without a session only the health of the application can be read", {
  s <- guarded_api()
  expect_equal(s$ask("/api/v1/health")$status, 200)
  # Also what does not exist, and what looks like the open address.
  for (path in c(SENSITIVE, "/api/v1/nope", "/", "/api/v1/health/", "//api/v1/health",
                 "/api/v1/health/../sync/status", "/API/v1/health", "/api/v1/sync/status/")) {
    for (method in c("GET", "HEAD", "POST", "OPTIONS")) {
      answer <- s$ask(path, method = method)
      expect_equal(answer$status, 401, info = paste(method, path))
      expect_equal(answer$json$error$code, "signed_out")
      expect_no_match(answer$body, "SECRETMARK")
    }
  }
  expect_equal(s$reads, 0)
  for (path in SENSITIVE) {
    expect_equal(s$ask(path, HTTP_COOKIE = cookie())$status, 200)
    expect_equal(s$ask(path, HTTP_AUTHORIZATION = bearer())$status, 200)
    expect_equal(s$ask(path, HTTP_COOKIE = paste0("a=b; ", cookie(), ";c=d"))$status, 200)
  }
})

test_that("a wrong, old, doubled or malformed proof is refused", {
  s <- guarded_api()
  other <- new_access()
  for (value in list(
    cookie(other$session), cookie(OWNER$key), cookie(""), cookie(toupper(OWNER$session)),
    cookie(substr(OWNER$session, 1, 63)), cookie(paste0(OWNER$session, "0")), OWNER$session,
    paste(cookie(), cookie(), sep = "; "), paste0("x", cookie()), paste0('"', cookie(), '"'),
    "", ";;;", "=", strrep("a", 1e5)
  )) {
    expect_equal(s$ask(HTTP_COOKIE = value)$status, 401)
  }
  # The framework itself may fail on these.
  for (value in list(c(cookie(), cookie()), NA_character_, "\xff\xfe=\xff")) {
    expect_true(suppressMessages(s$ask(HTTP_COOKIE = value))$status %in% c(401, 500))
    expect_false(is_signed_in(list(HTTP_COOKIE = value), OWNER))
  }
  for (value in list(
    bearer(other$key), bearer(OWNER$session), bearer(""), "Bearer", OWNER$key,
    paste("Basic", OWNER$key), paste("bearer", OWNER$key), paste0(bearer(), ", ", bearer()),
    paste("Bearer ", OWNER$key), c(bearer(), bearer()), NA_character_, "Bearer \xff"
  )) {
    expect_equal(s$ask(HTTP_AUTHORIZATION = value)$status, 401)
    # A wrong key is not made good by a cookie.
    expect_equal(s$ask(HTTP_AUTHORIZATION = value, HTTP_COOKIE = cookie())$status, 401)
  }
  expect_equal(s$reads, 0)
  # A session does not replace the other checks.
  expect_equal(s$ask(HTTP_COOKIE = cookie(), HTTP_ORIGIN = "http://example.com")$status, 403)
  expect_equal(s$ask(HTTP_COOKIE = cookie(), HTTP_SEC_FETCH_SITE = "cross-site")$status, 403)
  expect_equal(s$ask(HTTP_COOKIE = cookie(), host = "example.com:8000")$status, 403)
  expect_equal(s$reads, 0)
})

test_that("only the key itself makes a session, and only for an address of this computer", {
  s <- guarded_api()
  enter <- function(body, ...) {
    s$ask("/api/v1/session", method = "POST", body = charToRaw(body), ...)
  }
  # As a browser sends the form of a local file.
  made <- enter(paste0("key=", OWNER$key), HTTP_ORIGIN = "null",
                HTTP_SEC_FETCH_SITE = "cross-site")
  expect_equal(made$status, 303)
  expect_equal(made$headers$Location, "/")
  sent <- made$headers[["Set-Cookie"]]
  expect_match(sent, "; HttpOnly; SameSite=Strict", fixed = TRUE)
  expect_equal(s$ask(HTTP_COOKIE = sub(";.*", "", sent))$status, 200)
  for (text in paste0(unlist(made$headers), made$body)) expect_no_match(text, OWNER$key)
  for (body in c("", "key=", paste0("key=", OWNER$session), OWNER$key, paste0("KEY=", OWNER$key),
                 paste0("key=", OWNER$key, "&x=1"), paste0("x=1&key=", OWNER$key), "{", "%zz",
                 strrep("k", 68), strrep("key=", 1e4))) {
    answer <- enter(body)
    expect_equal(answer$status, 401)
    expect_null(answer$headers[["Set-Cookie"]])
  }
  expect_equal(enter(paste0("key=", OWNER$key), host = "example.com:8000")$status, 403)
  wrong <- s$ask("/api/v1/session", HTTP_COOKIE = cookie())
  expect_equal(wrong$status, 405)
  expect_equal(wrong$headers$Allow, "POST")
  # Each start has its own.
  expect_equal(anyDuplicated(unlist(replicate(20, new_access()[1:2]))), 0)
  expect_match(OWNER$key, "^[0-9a-f]{64}$")
})

test_that("nothing that a caller sends is in the log", {
  api <- build_api(function() stop("SECRETMARK in an error"), access = OWNER)
  log <- paste(capture_messages({
    send_request(api, "GET", "/api/v1/health")
  }), collapse = "")
  expect_match(log, '"route":"/api/v1/health"', fixed = TRUE)
  expect_no_match(log, "SECRETMARK")
  for (path in c("/SECRETMARK", "/api/v1/health/SECRETMARK", "/api/v1/health?token=SECRETMARK",
                 "/api/v1/SECRETMARK\n{\"level\":\"info\"}", "\xff", "", NA)) {
    request <- list(REQUEST_METHOD = "SECRETMARK", PATH_INFO = path)
    log <- capture_messages(
      handle_error(request, new.env(), simpleError(paste("SECRETMARK", path)))
    )
    found <- jsonlite::fromJSON(log)
    expect_equal(found[c("method", "route")], list(method = "other", route = "other"))
    expect_no_match(log, "SECRETMARK")
  }
  expect_equal(route_label(list()), "other")
})

test_that("the page of the owner is private, and belongs to the process that made it", {
  path <- file.path(normalizePath(local_dir()), "x.sqlite")
  config <- list(db_path = path, host = "127.0.0.1", port = httpuv::randomPort(),
                 frontend_port = 5999L)
  not_running <- function() {
    expect_error(open_sign_in(config, browse = stop), class = "superset_config_error")
  }
  expect_error(open_sign_in(config, browse = stop), class = "superset_config_error")
  write_sign_in(path, OWNER, config)
  file <- sign_in_file(path)
  expect_equal(format(file.mode(file)), "600")
  page <- paste(readLines(file), collapse = "\n")
  expect_match(page, 'method="post" action="http://127.0.0.1:5999/api/v1/session"', fixed = TRUE)
  # The page alone is what a killed backend leaves behind.
  not_running()
  server <- httpuv::startServer("127.0.0.1", config$port, list(call = function(req) NULL))
  on.exit(server$stop())
  opened <- NULL
  open_sign_in(config, browse = function(url) opened <<- url)
  expect_equal(opened, paste0("file://", file))
  expect_no_match(opened, OWNER$key)
  remove_sign_in(path, new_access())
  expect_true(file.exists(file))
  # Somebody else could have read or changed it.
  Sys.chmod(file, "644")
  not_running()
  remove_sign_in(path, OWNER)
  expect_false(file.exists(file))
  # The port belongs to another process, whose page must stay.
  expect_false(write_sign_in(path, OWNER, config))
  expect_false(file.exists(file))
})
