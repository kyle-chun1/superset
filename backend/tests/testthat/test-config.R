load_with <- function(...) load_config(c(...))

test_that("development defaults are local and outside the repository", {
  config <- load_with()
  expect_equal(config$environment, "development")
  expect_equal(config$host, "127.0.0.1")
  expect_identical(config$port, 8000L)
  expect_false(startsWith(config$db_path, dirname(backend_root)))
})

test_that("valid settings are parsed", {
  dir <- local_dir()
  path <- file.path(dir, "nested", "x.sqlite")
  config <- load_with(
    SUPERSET_ENV = "test", SUPERSET_HOST = "::1",
    SUPERSET_PORT = "9001", SUPERSET_DB_PATH = path
  )
  expect_equal(config, list(
    environment = "test", host = "::1", port = 9001L, frontend_port = 5173L, db_path = path
  ))
})

test_that("invalid settings are rejected", {
  expect_config_error <- function(...) {
    expect_error(load_with(...), class = "superset_config_error")
  }
  expect_config_error(SUPERSET_ENV = "staging")
  expect_config_error(SUPERSET_HOST = "0.0.0.0")
  for (port in c("abc", "80", "65536", "8000.5", "-1", "999999")) {
    expect_config_error(SUPERSET_PORT = port)
  }
  expect_config_error(SUPERSET_DB_PATH = "relative.sqlite")
  expect_config_error(SUPERSET_DB_PATH = tempdir())
  expect_config_error(SUPERSET_ENV = "production")
  expect_config_error(SUPERSET_ENV = "test")
})

test_that("a test database cannot be outside the temporary directory", {
  outside <- function(path) {
    expect_error(
      load_with(SUPERSET_ENV = "test", SUPERSET_DB_PATH = path), "temporary directory"
    )
  }
  outside("/var/lib/superset/database/superset.sqlite")
  outside(file.path(path.expand("~"), "superset.sqlite"))

  # A symlink inside the temporary directory must not be a way out of it.
  link <- file.path(local_dir(), "link")
  file.symlink(path.expand("~"), link)
  outside(file.path(link, "superset.sqlite"))
})

test_that("a .env file fills in only unset variables", {
  file <- file.path(local_dir(), ".env")
  writeLines(c("# comment", "", "SUPERSET_PORT=9100", "SUPERSET_HOST=\"::1\""), file)
  withr::local_envvar(SUPERSET_PORT = "9200", SUPERSET_HOST = NA)
  load_env_file(file)
  expect_equal(Sys.getenv("SUPERSET_PORT"), "9200")
  expect_equal(Sys.getenv("SUPERSET_HOST"), "::1")

  writeLines("PATH=/nowhere", file)
  expect_error(load_env_file(file), class = "superset_config_error")
})

test_that("the settings of synchronization come from a file, and a bad one changes nothing", {
  load <- function(value) load_sync_config(c(SUPERSET_SYNC_SETTINGS_FILE = value))
  path <- tempfile("PRIVATE-MARKER", fileext = ".json")
  on.exit(unlink(path))
  approved <- list(settings = sync_settings(), problem = NULL)
  expect_equal(load_sync_config(character()), approved)
  expect_equal(load(""), approved)

  writeLines('{"history_start": "2020-01-01", "run_requests": 50}', path)
  expect_equal(load(path)$settings[c("history_start", "run_requests", "day_requests")],
               list(history_start = "2020-01-01", run_requests = 50, day_requests = 500))
  expect_null(load(path)$problem)

  # Each falls back to the approved limits and says why, without the value or the path.
  bad <- c(
    '{"run_requests": 101}', '{"run_requests": "PRIVATE-MARKER"}', '{"PRIVATE-MARKER": 1}',
    '{"history_start": "2020-02-30"}', '{"run_requests": 1.5}', '{"day_requests": 10}',
    '{"run_requests": 5, "run_requests": 6}', "[1]", "5", "PRIVATE-MARKER", "", "{"
  )
  for (text in bad) {
    writeLines(text, path)
    expect_equal(load(path)$settings, approved$settings, info = text)
    expect_type(load(path)$problem, "character")
    expect_no_match(load(path)$problem, "PRIVATE-MARKER")
  }
  for (value in c("relative.json", file.path(tempdir(), "PRIVATE-MARKER-missing"), tempdir())) {
    expect_equal(load(value)$settings, approved$settings)
    expect_no_match(load(value)$problem, "PRIVATE-MARKER")
  }
})
