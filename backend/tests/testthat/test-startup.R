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
  expect_match(first$output, '"migrations_applied":1', fixed = TRUE)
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
  base <- paste0("http://127.0.0.1:", port, "/api/v1/")
  read <- function(path) jsonlite::fromJSON(paste0(base, path))
  for (i in 1:100) {
    if (!inherits(try(suppressWarnings(read("health")), silent = TRUE), "try-error")) break
    Sys.sleep(0.1)
  }
  list(read = read, log = function() paste(readLines(log), collapse = "\n"))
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

test_that("the live check refuses to run without --live, or while disabled", {
  check <- function(settings, args = character()) {
    withr::local_dir(backend_root)
    output <- suppressWarnings(system2(
      file.path(R.home("bin"), "Rscript"), c("garmin_check.R", args),
      env = paste0(names(settings), "=", settings), stdout = TRUE, stderr = TRUE
    ))
    list(status = attr(output, "status"), output = paste(output, collapse = "\n"))
  }
  base <- c(SUPERSET_ENV = "test")
  no_flag <- check(base)
  expect_equal(no_flag$status, 1L)
  expect_match(no_flag$output, "--live")
  disabled <- check(base, "--live")
  expect_equal(disabled$status, 1L)
  expect_match(disabled$output, "disabled")
  enabled <- check(
    c(base, SUPERSET_GARMIN_ENABLED = "true", SUPERSET_GARMIN_API_KEY_FILE = local_key_file()),
    "--live"
  )
  expect_equal(enabled$status, 1L)
  expect_match(enabled$output, "Test runs cannot contact Garmin")
})
