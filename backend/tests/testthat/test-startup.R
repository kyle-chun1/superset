run_backend <- function(..., args = "--init-db") {
  withr::local_dir(backend_root)
  output <- suppressWarnings(system2(
    file.path(R.home("bin"), "Rscript"), c("plumber.R", args),
    env = paste0(names(c(...)), "=", c(...)), stdout = TRUE, stderr = TRUE
  ))
  list(status = attr(output, "status") %||% 0L, output = paste(output, collapse = "\n"))
}

test_that("--init-db creates an owner-only database and can be repeated", {
  path <- file.path(local_dir(), "db", "x.sqlite")
  settings <- c(SUPERSET_ENV = "test", SUPERSET_DB_PATH = path)
  first <- run_backend(settings)
  expect_equal(first$status, 0L)
  count <- sprintf('"migrations_applied":%d', nrow(read_migrations(migrations_dir)))
  expect_match(first$output, count, fixed = TRUE)
  expect_equal(format(file.mode(path)), "600")
  expect_match(run_backend(settings)$output, '"migrations_applied":0', fixed = TRUE)
})

test_that("invalid startup exits with an error", {
  bad <- run_backend(c(SUPERSET_ENV = "test", SUPERSET_HOST = "0.0.0.0"), args = character())
  expect_equal(bad$status, 1L)
  expect_match(bad$output, "startup_failed.*loopback")
  expect_equal(run_backend(c(SUPERSET_ENV = "test"), args = "--typo")$status, 1L)
})

start_backend <- function(..., env = parent.frame()) {
  port <- httpuv::randomPort()
  log <- file.path(local_dir(env), "log")
  settings <- c(
    SUPERSET_ENV = "test", SUPERSET_PORT = as.character(port),
    SUPERSET_DB_PATH = file.path(local_dir(env), "x.sqlite"), ...
  )
  process <- processx::process$new(
    file.path(R.home("bin"), "Rscript"), "plumber.R",
    wd = backend_root, env = c("current", settings), stdout = log, stderr = log
  )
  do.call(on.exit, list(bquote(.(process$kill)()), add = TRUE), envir = env)
  file <- sign_in_file(settings[["SUPERSET_DB_PATH"]])
  key <- function() {
    sub('.*value="([0-9a-f]{64})".*', "\\1", grep("value", readLines(file), value = TRUE))
  }
  # Raw text, because the tests have no client for the network, and to send what is malformed.
  ask <- function(path, ..., method = "GET", body = "") {
    con <- socketConnection("127.0.0.1", port, blocking = TRUE, open = "r+b", timeout = 5)
    on.exit(close(con))
    head <- c(sprintf("%s %s HTTP/1.1", method, path), sprintf("Host: 127.0.0.1:%d", port), ...,
              "Connection: close")
    writeBin(c(charToRaw(paste0(paste(head, collapse = "\r\n"), "\r\n\r\n")), charToRaw(body)), con)
    answer <- paste(readLines(con, warn = FALSE), collapse = "\n")
    list(status = as.integer(substr(answer, 10, 12)), text = answer,
         body = sub("^.*?\n\n", "", gsub("\r", "", answer)))
  }
  read <- function(path) {
    jsonlite::fromJSON(ask(
      paste0("/api/v1/", path), paste("Authorization: Bearer", key())
    )$body)
  }
  for (i in 1:100) {
    if (!inherits(try(suppressWarnings(ask("/api/v1/health")), silent = TRUE), "try-error")) break
    Sys.sleep(0.1)
  }
  list(read = read, ask = ask, key = key, file = file, process = process,
       log = function() paste(readLines(log), collapse = "\n"))
}

test_that("the application runs without any Garmin settings", {
  backend <- start_backend()
  expect_equal(backend$read("health")$status, "ok")
  expect_equal(backend$read("integrations/garmin/status")$status, "disabled")
  expect_no_match(backend$log(), "garmin")
})

test_that("bad Garmin settings are logged and stop nothing else", {
  backend <- start_backend(
    SUPERSET_GARMIN_ENABLED = "true", SUPERSET_GARMIN_API_KEY_FILE = "SYNTHETIC-relative-path"
  )
  expect_equal(backend$read("health")$status, "ok")
  expect_equal(backend$read("integrations/garmin/status")$status, "configuration_invalid")
  expect_match(backend$log(), "garmin_config_invalid.*must be an absolute path")
  expect_no_match(backend$log(), "SYNTHETIC")
})

test_that("a running application answers only its owner, and hostile requests leave no trace", {
  backend <- start_backend()
  status <- "/api/v1/sync/status"
  expect_equal(format(file.mode(backend$file)), "600")
  expect_equal(backend$ask(status)$status, 401)
  expect_equal(backend$ask("/api/v1/integrations/garmin/status")$status, 401)
  expect_equal(backend$read("sync/status")$state, "never_run")
  key <- backend$key()
  form <- paste0("key=", key)
  made <- backend$ask(
    "/api/v1/session", "Origin: null", "Content-Type: application/x-www-form-urlencoded",
    paste("Content-Length:", nchar(form)), method = "POST", body = form
  )
  expect_equal(made$status, 303)
  session <- regmatches(made$text, regexpr("superset_session=[0-9a-f]{64}", made$text))
  expect_match(backend$ask(status, paste("Cookie:", session))$body, "never_run")
  for (answer in list(
    backend$ask(status, paste("Cookie:", session), paste("Cookie:", session)),
    backend$ask(status, "Cookie: %ff=SECRETMARK; ;=;"),
    backend$ask(status, "Cookie: \xff\xfe=SECRETMARK"),
    backend$ask(status, "Authorization: Bearer SECRETMARK"),
    backend$ask(paste0(status, "?key=SECRETMARK")), backend$ask("/SECRETMARK/%ff%zz?%zz=%ff"),
    backend$ask(status, method = "SECRETMARK"),
    backend$ask("/api/v1/session", "Content-Type: application/json", "Content-Length: 12",
                method = "POST", body = '{"SECRETMARK'),
    backend$ask("/api/v1/session", "Content-Type: SECRETMARK", "Content-Length: 1",
                method = "POST", body = "x"),
    backend$ask("/api/v1/health", "Content-Type: SECRETMARK", "Content-Length: 1",
                method = "PUT", body = "x")
  )) {
    # NA: the server closes the connection without an answer.
    expect_true(answer$status %in% c(NA, 400:405, 500))
    expect_no_match(answer$text, "never_run|SECRETMARK")
  }
  for (secret in c("SECRETMARK", key, session)) expect_no_match(backend$log(), secret)
  expect_equal(backend$ask("/api/v1/health")$status, 200)
  backend$process$interrupt()
  backend$process$wait(5000)
  expect_false(file.exists(backend$file))
})
