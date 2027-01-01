# The owner-run check of original files, always with synthetic answers.

activity_list <- function(..., mode = "0600", env = parent.frame()) {
  path <- file.path(local_dir(env), "activities")
  writeLines(c(...), path)
  Sys.chmod(path, mode, use_umask = FALSE)
  path
}

run_files <- function(answers = list(), ids = c("101", "102", "103")[seq_along(answers)],
                      args = c("--live", "--activities", activity_list(ids)), tokens = NULL,
                      decode = NULL, seconds = FILE_CHECK_SECONDS, client = garmin_client,
                      requests = c(files = 3L, token_exchanges = 2L)) {
  server <- fake_garmin(answers, tokens)
  base <- local_base()
  key_file <- local_key_file()
  opened <- 0L
  open <- function(limit) {
    opened <<- opened + 1L # nolint: assignment_linter.
    client(garmin_settings(key_file), dirname(backend_root), send = server$send, limit = limit)
  }
  default <- function(file, timeout_seconds) run_decoder(file, timeout_seconds, root = decoder_root)
  result <- run_file_check(
    args, open, if (is.null(decode)) default else decode, base, dirname(backend_root), seconds,
    requests, permitted = TRUE
  )
  c(result, list(
    report = if (!is.null(result$output) && startsWith(result$output, "{")) {
      jsonlite::parse_json(result$output)
    },
    opened = opened, server = server, left = list.files(base, all.files = TRUE, no.. = TRUE)
  ))
}

outcome_list <- function(run) vapply(run$report$activities, function(a) a$outcome, "")
ordinary <- function() recording_answer("ordinary.zip")

# ---- Arguments and the list --------------------------------------------------------

test_that("help and the default mode contact nobody and open no settings", {
  help <- run_files(args = "--help")
  expect_equal(help$output, FILE_CHECK_HELP)
  expect_equal(help$opened, 0L)
  for (args in list(character(), c("--activities", activity_list("101")))) {
    run <- run_files(args = args)
    expect_equal(run$status, 0L)
    expect_match(run$report$mode, "not contacted")
    expect_equal(run$opened, 0L)
    expect_equal(run$report$requests, list(files = 0L, token_exchanges = 0L))
    expect_length(run$left, 0)
  }
})

test_that("wrong arguments are refused before anything else and never repeated", {
  for (args in list(
    "--live", c("--live", "--live"), "--activities", c("--activities", "--live"),
    c("--activities", ""), "PRIVATE-MARKER", c("--help", "--live"), c("--live", "PRIVATE-MARKER"),
    c("--activities", "a", "--activities", "b"), "--url=https://example.com"
  )) {
    run <- run_files(args = args)
    expect_equal(run$status, 1L)
    expect_equal(run$opened, 0L)
    expect_null(run$output)
    expect_no_match(run$error, "PRIVATE|example")
  }
})

test_that("the list must be private, outside the repository and hold few identifiers", {
  refused <- function(path) {
    run <- run_files(args = c("--live", "--activities", path))
    expect_equal(run$status, 1L)
    expect_equal(run$opened, 0L)
    expect_no_match(run$error, "PRIVATE|101")
  }
  refused("/missing/PRIVATE-MARKER")
  refused(activity_list("101", mode = "0644"))
  refused(activity_list(character()))
  refused(activity_list("# only a comment"))
  refused(activity_list("101", "102", "103", "104"))
  refused(activity_list("101", "101"))
  refused(activity_list("101", "PRIVATE-MARKER"))
  refused(activity_list("101 102"))
  refused(activity_list("https://example.com/101"))
  refused(activity_list(rep("# long", 500), "101"))
  target <- activity_list("101")
  link <- file.path(local_dir(), "link")
  file.symlink(target, link)
  refused(link)
  expect_equal(
    read_activity_list(activity_list("# mine", "", " 9007199254740993 ", "7"), backend_root, 3),
    c("9007199254740993", "7")
  )
  expect_error(read_activity_list(target, dirname(target)), "unsafe")
})

# ---- Requests -----------------------------------------------------------------------

test_that("three activities take three downloads and one token", {
  run <- run_files(list(ordinary(), ordinary(), ordinary()))
  expect_equal(run$status, 0L)
  expect_equal(outcome_list(run), rep("ok", 3))
  expect_equal(run$report$requests, list(files = 3L, token_exchanges = 1L))
  expect_length(run$server$requests, 3)
  first <- run$report$activities[[1]]
  expect_equal(first$activity, "Activity 1")
  expect_equal(first$media_type, "application/x-zip-compressed")
  expect_equal(first$recordings[[1]]$samples$count, 6L)
  expect_true(first$file_removed)
  expect_true(run$report$temporary_files$all_removed)
  expect_length(run$left, 0)
})

test_that("the command itself allows one activity, one download and one token", {
  expect_equal(FILE_CHECK_REQUESTS, c(files = 1L, token_exchanges = 1L))
  expect_equal(formals(run_file_check)$requests, quote(FILE_CHECK_REQUESTS))
  script <- readLines(file.path(backend_root, "garmin_fit_check.R"))
  expect_no_match(script, "requests")

  two <- run_files(list(ordinary(), ordinary()), requests = FILE_CHECK_REQUESTS)
  expect_equal(two$status, 1L)
  expect_equal(two$opened, 0L)
  one <- run_files(list(ordinary()), requests = FILE_CHECK_REQUESTS)
  expect_equal(one$report$requests, list(files = 1L, token_exchanges = 1L))
  # A refused token is not replaced, and nothing is repeated.
  for (status in c(401, 500)) {
    failed <- run_files(
      list(respond("", status), ordinary()), "101", requests = FILE_CHECK_REQUESTS
    )
    expect_length(failed$server$requests, 1)
    expect_equal(failed$server$exchanges, 1L)
  }
  # Not even a failing token request.
  token <- run_files(
    list(ordinary()), "101", tokens = list(respond("", 503), respond("", 503)),
    requests = FILE_CHECK_REQUESTS
  )
  expect_length(token$server$requests, 0)
  expect_equal(token$server$exchanges, 1L)
})

test_that("problems that would repeat stop the run, and others do not", {
  for (status in c(401, 403, 429)) {
    run <- run_files(list(respond("", status), ordinary(), ordinary()))
    expect_equal(outcome_list(run)[2:3], c("skipped", "skipped"))
    expect_equal(run$status, 2L)
    expect_length(run$server$requests, 1)
    expect_equal(run$server$exchanges, 1L)
  }
  refused <- run_files(list(ordinary(), ordinary()), tokens = list(respond("", 401)))
  expect_equal(outcome_list(refused), c("authentication_failed", "skipped"))
  expect_length(refused$server$requests, 0)

  run <- run_files(list(respond("", 404), garmin_error("timeout"), ordinary()))
  expect_equal(outcome_list(run), c("not_found", "timeout", "ok"))
  expect_equal(run$status, 2L)
  expect_length(run$server$requests, 3)
})

test_that("the budget refuses further and other requests before they are sent", {
  sent <- 0L
  budget <- file_check_budget(100, c(files = 3L, token_exchanges = 2L))
  send <- budget$limit(function(request) sent <<- sent + 1L) # nolint: assignment_linter.
  file <- list(operation = "activity_file", path = "/x", timeout = 1)
  token <- list(operation = "token_exchange", path = GARMIN_TOKEN_PATH, timeout = 1)
  for (i in 1:3) send(file)
  for (i in 1:2) send(token)
  other <- list(operation = "activity_list", path = "/y", timeout = 1)
  for (request in list(file, token, other)) {
    expect_garmin_error(send(request), "internal_integration_error")
  }
  expect_equal(sent, 5L)
})

test_that("one time limit covers the whole run", {
  timeouts <- numeric()
  budget <- file_check_budget(50)
  budget$limit(function(request) timeouts <<- request$timeout)( # nolint: assignment_linter.
    list(operation = "activity_file", timeout = 180)
  )
  expect_lte(timeouts, 50)
  expect_garmin_error(
    file_check_budget(0)$limit(identity)(list(operation = "activity_file", timeout = 1)), "timeout"
  )

  # Two seconds for the work. The first decoding is slow, so nothing else starts.
  calls <- 0L
  slow <- function(file, timeout_seconds) {
    calls <<- calls + 1L # nolint: assignment_linter.
    if (calls == 1L) {
      return(run_decoder(file, timeout_seconds, root = decoder_root))
    }
    expect_lte(timeout_seconds, 2)
    Sys.sleep(max(timeout_seconds - 0.8, 0))
    list(error = "timeout", seconds = 1, peak_memory_mib = 1)
  }
  run <- run_files(
    list(ordinary(), ordinary()), decode = slow, seconds = FILE_CHECK_RESERVE_SECONDS + 2
  )
  expect_equal(outcome_list(run), c("timeout", "skipped"))
  expect_equal(run$report$activities[[2]]$reason, "time_limit")
  expect_length(run$server$requests, 1)

  # Work that ignores its limit is interrupted.
  stuck <- run_files(
    list(ordinary()), decode = function(...) repeat Sys.sleep(0.05),
    seconds = FILE_CHECK_RESERVE_SECONDS + 1
  )
  expect_equal(stuck$status, 1L)
  expect_length(stuck$left, 0)
})

# ---- Privacy and cleaning up --------------------------------------------------------

test_that("nothing private is printed, whether the run works or fails", {
  secrets <- paste(c(
    "PRIVATE", "9007199254740993", "512345", "112345", "987654321", "305419896", "77123456",
    "SYNTHETIC", "2030-01", "1262736", "superset-original", "position_l"
  ), collapse = "|")
  leaking <- function(request) stop("PRIVATE-MARKER in a library error")
  decoders <- list(NULL, function(...) stop("PRIVATE-MARKER"))
  answers <- list(
    recording_answer("private.zip"), recording_answer("traversal.zip"),
    recording_answer("truncated.zip"), respond("PRIVATE-MARKER", 500),
    recording_answer("private.zip", "application/PRIVATE-MARKER"), leaking
  )
  for (answer in answers) {
    for (decode in decoders) {
      run <- NULL
      shown <- capture.output(
        run <- run_files(list(answer), "9007199254740993", decode = decode),
        type = "message"
      )
      text <- paste(c(run$output, run$error, shown), collapse = "\n")
      expect_true(nzchar(text))
      expect_no_match(text, secrets)
      expect_length(run$left, 0)
    }
  }
  good <- run_files(list(recording_answer("private.zip")), "9007199254740993")
  expect_equal(good$report$activities[[1]]$recordings[[1]]$excluded_data_present$location, TRUE)
})

test_that("a refused file is reported and removed", {
  run <- run_files(list(
    recording_answer("traversal.zip"), recording_answer("truncated.zip"),
    recording_answer("heavy.zip")
  ))
  expect_equal(outcome_list(run), c("unsafe_path", "damaged_recording", "memory_limit"))
  expect_true(run$report$temporary_files$all_removed)
  expect_equal(run$status, 2L)
})

test_that("a decoder that does not work is noticed before a download", {
  run <- run_files(list(ordinary()), decode = function(...) list(error = "decoder_unavailable"))
  expect_equal(run$status, 1L)
  expect_match(run$error, "make setup")
  expect_equal(run$opened, 0L)
})

test_that("the real script refuses live mode in tests and creates no database", {
  data <- local_dir()
  script <- function(...) {
    processx::run(
      "Rscript", c("garmin_fit_check.R", ...), wd = backend_root, error_on_status = FALSE,
      env = c("current", SUPERSET_ENV = "test", SUPERSET_DB_PATH = file.path(data, "x.sqlite"),
              SUPERSET_GARMIN_ENABLED = "true", SUPERSET_GARMIN_KEY_FILE = local_key_file())
    )
  }
  live <- script("--live", "--activities", activity_list("101"))
  expect_equal(live$status, 1L)
  expect_match(live$stderr, LIVE_CHECKS_REFUSED, fixed = TRUE)
  expect_equal(script("--help")$status, 0L)
  expect_length(list.files(data), 0)
})

# Runs the check in a process of its own whose decoder never finishes.
interrupted_run <- function(base, list_file, key_file) {
  marker <- file.path(base, "started")
  process <- callr::r_bg(function(root, base, list_file, key_file, marker, settings, archive) {
    setwd(root)
    source("R/load.R")
    load_backend(".")
    first <- TRUE
    decode <- function(file, timeout_seconds) {
      if (first) {
        first <<- FALSE
        return(run_decoder(file, timeout_seconds))
      }
      # A real decoder process that hangs, to see that it ends as well.
      child <- processx::process$new("sleep", "300", supervise = TRUE)
      writeLines(as.character(child$get_pid()), paste0(marker, "-pid"))
      file.create(marker)
      repeat Sys.sleep(0.05)
    }
    send <- function(request) {
      if (request$path == GARMIN_TOKEN_PATH) {
        return(list(
          status = 200L, headers = list("content-type" = "text/plain"),
          body = charToRaw("SYNTHETIC")
        ))
      }
      request$sink$write(readBin(archive, "raw", 1e5))
      request$sink$close(TRUE)
      list(status = 200L, headers = list("content-type" = "application/zip"), body = raw())
    }
    open <- function(limit) garmin_client(settings, send = send, limit = limit)
    run_file_check(
      c("--live", "--activities", list_file), open, decode, base, permitted = TRUE
    )[c("status", "error")]
  }, list(
    backend_root, base, list_file, key_file, marker, garmin_settings(key_file),
    recording_files("ordinary.zip")
  ))
  for (i in 1:200) {
    if (file.exists(marker) || !process$is_alive()) break
    Sys.sleep(0.05)
  }
  expect_true(file.exists(marker))
  list(process = process, child = as.integer(readLines(paste0(marker, "-pid"))))
}

test_that("Ctrl-C removes the file at once", {
  base <- local_base()
  run <- interrupted_run(base, activity_list("101"), local_key_file())
  expect_length(workspaces_in(base), 1)
  run$process$interrupt()
  run$process$wait(10000)
  expect_length(workspaces_in(base), 0)
})

test_that("after a forced end, the decoder stops and the next run removes the file", {
  base <- local_base()
  other <- file.path(base, "unrelated")
  writeLines("keep", other)
  run <- interrupted_run(base, activity_list("101"), local_key_file())
  run$process$signal(9L)
  run$process$wait(10000)
  expect_length(workspaces_in(base), 1)
  expect_true(file.exists(file.path(workspaces_in(base), "download")))
  for (i in 1:200) {
    if (!run$child %in% ps::ps_pids()) break
    Sys.sleep(0.05)
  }
  expect_false(run$child %in% ps::ps_pids())

  decode <- function(file, timeout_seconds) run_decoder(file, timeout_seconds, root = decoder_root)
  result <- run_file_check(character(), NULL, decode, base, dirname(backend_root))
  report <- jsonlite::parse_json(result$output)
  expect_equal(report$temporary_files$leftovers_found, 1L)
  expect_equal(report$temporary_files$leftovers_removed, 1L)
  expect_length(workspaces_in(base), 0)
  expect_equal(readLines(other), "keep")
})
