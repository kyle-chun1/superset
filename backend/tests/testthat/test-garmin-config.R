load_garmin <- function(...) load_garmin_config(c(...))
source_root <- dirname(backend_root)

test_that("the integration is off by default", {
  config <- load_garmin()
  expect_false(config$enabled)
  expect_null(config$problem)
  expect_equal(garmin_status(config, source_root)$status, "disabled")
  expect_garmin_error(garmin_client(config), "integration_disabled")
})

test_that("valid settings are read", {
  config <- load_garmin(
    SUPERSET_GARMIN_ENABLED = "true", SUPERSET_GARMIN_API_KEY_FILE = "/x/key",
    SUPERSET_GARMIN_TIMEOUT_SECONDS = "45"
  )
  expect_true(config$enabled)
  expect_equal(config$key_file, "/x/key")
  expect_identical(config$timeout_seconds, 45L)
  expect_null(config$problem)
})

test_that("invalid settings are described without their value and block the client", {
  expect_problem <- function(...) {
    config <- load_garmin(...)
    expect_match(config$problem, "^SUPERSET_GARMIN_")
    expect_no_match(config$problem, "bad-value|999")
    expect_equal(garmin_status(config, source_root)$status, "configuration_invalid")
    expect_garmin_error(garmin_client(config), "configuration_invalid")
  }
  expect_problem(SUPERSET_GARMIN_ENABLED = "bad-value")
  expect_problem(SUPERSET_GARMIN_ENABLED = "true", SUPERSET_GARMIN_API_KEY_FILE = "bad-value")
  for (timeout in c("bad-value", "4", "121", "999", "-1", "5.5")) {
    expect_problem(SUPERSET_GARMIN_ENABLED = "true", SUPERSET_GARMIN_TIMEOUT_SECONDS = timeout)
  }
})

test_that("no setting changes where credentials are sent", {
  expect_equal(GARMIN_ORIGIN, "https://personal.connectapi.garmin.com")
  expect_equal(
    load_garmin(SUPERSET_GARMIN_ENABLED = "true"),
    load_garmin(
      SUPERSET_GARMIN_ENABLED = "true", SUPERSET_GARMIN_BASE_URL = "https://evil.example",
      GARMIN_PERSONAL_API_BASE_URL = "https://evil.example"
    )
  )
})

test_that("a test environment cannot build a client that reaches Garmin", {
  expect_garmin_error(
    garmin_client(garmin_settings(local_key_file()), source_root), "integration_disabled"
  )
})

test_that("a good key file is read and trimmed", {
  key <- garmin_file_credentials(local_key_file(paste0("  ", FAKE_KEY, " ")), source_root)
  expect_equal(key(), FAKE_KEY)
})

test_that("a missing key file is reported as missing", {
  path <- file.path(local_dir(), "nothing")
  expect_garmin_error(garmin_file_credentials(path, source_root)(), "credential_missing")
  expect_garmin_error(garmin_file_credentials(NULL, source_root)(), "credential_missing")
  expect_equal(garmin_status(garmin_settings(path), source_root)$status, "not_configured")
})

test_that("unsafe or unusable key files are refused, and errors reveal nothing", {
  expect_refused <- function(path, root = source_root) {
    error <- expect_garmin_error(garmin_file_credentials(path, root)(), "credential_invalid")
    expect_no_match(conditionMessage(error), "SYNTHETIC|garmin-key|/")
  }
  for (mode in c("0644", "0640", "0604", "0620", "0610")) {
    path <- local_key_file(mode = mode)
    expect_refused(path)
    expect_equal(
      garmin_status(garmin_settings(path), source_root)$status, "configuration_invalid"
    )
  }
  expect_refused(local_dir())

  link <- file.path(local_dir(), "link")
  file.symlink(local_key_file(), link)
  expect_refused(link)

  open_folder <- local_key_file()
  Sys.chmod(dirname(open_folder), "0777", use_umask = FALSE)
  expect_refused(open_folder)

  # A key inside the repository could be committed, also through a linked folder.
  inside <- local_key_file()
  expect_refused(inside, root = dirname(inside))
  folder_link <- file.path(local_dir(), "folder")
  file.symlink(dirname(inside), folder_link)
  expect_refused(file.path(folder_link, "garmin-key"), root = dirname(inside))

  for (key in c("", "   ", "two words", "line\nbreak", strrep("k", 5000))) {
    expect_refused(local_key_file(key))
  }
  # A zero byte, and an accented letter in UTF-8.
  for (bytes in list(c(75, 0, 75), c(75, 0xc3, 0xa9))) {
    binary <- local_key_file()
    writeBin(as.raw(bytes), binary)
    expect_refused(binary)
  }

  unreadable <- local_key_file(mode = "0000")
  if (file.access(unreadable, 4) != 0) expect_refused(unreadable)
})

test_that("a usable key file never counts as a verified connection", {
  status <- garmin_status(garmin_settings(local_key_file()), source_root)
  expect_equal(status, list(status = "live_unverified", live_verified = FALSE))
})
