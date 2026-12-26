# The live check, always with synthetic answers. The dates used here are invented.
TODAY <- as.Date("2030-01-07")
WEEK <- c("--live", "--from", "2028-02-26", "--to", "2028-03-03")
# For the real script, which uses the real clock.
PAST_WEEK <- c("--live", "--from", "2024-02-26", "--to", "2024-03-03")

# Run the whole command. `opened` counts attempts to load settings and create a
# client, which must come after every argument check.
run_check <- function(args, server = fake_garmin(), today = TODAY, env = parent.frame()) {
  opened <- 0L
  client <- test_client(server, env = env)
  open <- function() {
    opened <<- opened + 1L # nolint: assignment_linter.
    client
  }
  result <- run_garmin_check(args, open, today)
  text <- paste(result$output, collapse = "\n")
  report <- if (startsWith(text, "[")) jsonlite::parse_json(text)
  if (!is.null(report)) names(report) <- vapply(report, function(r) r$operation, "")
  c(result[c("status", "output", "error")], list(report = report, opened = opened))
}

no_data <- respond("", 204)
empty_answers <- list(respond("[]"), respond("[]"), no_data, respond('{"data": []}'), respond("[]"))

historical_answers <- function() {
  list(
    respond(fixture("historical_activity_list")), respond("[]"),
    respond(fixture("historical_activity_detail")), respond(fixture("historical_sleep")),
    no_data, respond('{"data": [{"calendarDate": "2028-02-26", "heartRate": null}]}'),
    respond("[]")
  )
}

outcomes <- function(run) vapply(run$report, function(r) r$outcome, "")

# ---- Arguments and dates ----------------------------------------------------------

test_that("the default covers today and the six days before it", {
  expect_equal(
    parse_check_arguments("--live", as.Date("2028-03-03")),
    list(from = as.Date("2028-02-26"), to = as.Date("2028-03-03"))
  )
  server <- fake_garmin(empty_answers)
  expect_equal(run_check("--live", server)$status, 0L)
  expect_equal(server$requests[[1]]$query$startDate, "2030-01-01")
  expect_equal(server$requests[[1]]$query$endDate, "2030-01-07")
})

test_that("valid ranges of one to seven days are accepted, in any flag order", {
  accepted <- function(from, to, today = TODAY) {
    expect_equal(
      parse_check_arguments(c("--live", "--from", from, "--to", to), today),
      list(from = as.Date(from), to = as.Date(to))
    )
  }
  accepted("2028-02-26", "2028-03-03")
  accepted("2028-02-29", "2028-02-29")
  accepted("2029-06-01", "2029-06-03")
  accepted("2030-01-07", "2030-01-07")
  expect_equal(
    parse_check_arguments(c("--to", "2029-06-03", "--live", "--from", "2029-06-01"), TODAY),
    list(from = as.Date("2029-06-01"), to = as.Date("2029-06-03"))
  )
})

test_that("day counts do not depend on the time zone, clock changes or language", {
  zone <- Sys.getenv("TZ", unset = NA)
  on.exit(if (is.na(zone)) Sys.unsetenv("TZ") else Sys.setenv(TZ = zone))
  # Clocks change inside these weeks in New York. Kiritimati is 14 hours ahead.
  for (tz in c("America/New_York", "Pacific/Kiritimati", "UTC")) {
    Sys.setenv(TZ = tz)
    for (from in as.list(as.Date(c("2029-03-08", "2029-11-01")))) {
      args <- function(days) c("--live", "--from", format(from), "--to", format(from + days))
      expect_equal(parse_check_arguments(args(6), TODAY)$to, from + 6)
      expect_error(parse_check_arguments(args(7), TODAY), "at most 7 days")
    }
  }
})

test_that("bad arguments are refused before settings, the key or the network", {
  dates <- function(from, to) c("--live", "--from", from, "--to", to)
  day <- "2029-06-01"
  bad <- list(
    "needs --live" = list(character(), c("--from", day, "--to", day)),
    "used together" = list(c("--live", "--from", day), c("--live", "--to", day)),
    "each need a date" = list(
      c("--live", "--from"), c("--live", "--from", day, "--to"),
      c("--live", "--from", "--to", day)
    ),
    "more than once" = list(
      c(dates(day, day), "--from", day), c(dates(day, day), "--to", day), c("--live", "--live")
    ),
    "not supported" = list(
      c("--live", "--unknown"), c("--live", "SYNTHETIC-secret"), c("--live", ""),
      c("--live", paste0("--from=", day)), c("--live", "--help"), c("--help", "--live"),
      c(dates(day, day), "--all"), "-h", "--LIVE"
    ),
    "real dates" = lapply(
      c(
        "2029-02-30", "2029-13-01", "2029-00-10", "2029-5-1", "05/31/2029", "2029-02-29",
        "2100-02-29", "2029-05-31T12:00:00Z", " 2029-05-31", "2029-05-31 ", "2029-05-31\n",
        "20290531", "", "NA", "today", "SYNTHETIC-secret", "\u0662029-05-31"
      ),
      function(date) dates(date, day)
    ),
    "not be later" = list(dates("2029-06-02", day)),
    "in the future" = list(dates("2030-01-07", "2030-01-08")),
    "at most 7 days" = list(dates("2029-06-01", "2029-06-08"), dates("2020-01-01", "2029-12-31"))
  )
  for (message in names(bad)) {
    for (args in bad[[message]]) {
      server <- fake_garmin()
      run <- run_check(args, server)
      expect_equal(run$status, 1L)
      expect_match(run$error, message, fixed = TRUE)
      expect_match(run$error, "--help", fixed = TRUE)
      expect_no_match(run$error, "SYNTHETIC|2029|2030")
      expect_null(run$output)
      expect_equal(c(run$opened, server$exchanges, length(server$requests)), c(0, 0, 0))
    }
  }
  expect_match(run_check(dates("2029-06-02", "2029-02-30"))$error, "real dates")
})

test_that("help needs nothing and touches nothing", {
  run <- run_check("--help")
  expect_equal(run[c("status", "error", "opened")], list(status = 0L, error = NULL, opened = 0L))
  for (text in c("--live", "--from", "--to", "YYYY-MM-DD", "at most\n7 days", "Exit status")) {
    expect_match(run$output, text, fixed = TRUE)
  }
})

# ---- The command as a process -------------------------------------------------------

# A copy of the script and code, so that `../.env` is a file made by the test.
run_script <- function(args, dotenv, settings = character(), env = parent.frame()) {
  root <- local_dir(env)
  dir.create(file.path(root, "backend"))
  file.copy(file.path(backend_root, c("garmin_check.R", "R")), file.path(root, "backend"),
    recursive = TRUE
  )
  writeLines(dotenv, file.path(root, ".env"))
  libraries <- c(R_LIBS = paste(.libPaths(), collapse = .Platform$path.sep))
  processx::run(
    file.path(R.home("bin"), "Rscript"), c("garmin_check.R", args),
    wd = file.path(root, "backend"), env = c("current", libraries, settings),
    error_on_status = FALSE
  )
}

test_that("settings are read only after the arguments are accepted", {
  # The first line keeps the integration off. The second makes loading it an error.
  unreadable <- c("SUPERSET_GARMIN_ENABLED=false", "SYNTHETIC-secret")
  help <- run_script("--help", unreadable)
  expect_equal(help$status, 0L)
  expect_match(help$stdout, "Usage")
  expect_equal(help$stderr, "")

  invalid <- run_script(c("--live", "--from", "SYNTHETIC-date"), unreadable)
  expect_equal(invalid$status, 1L)
  expect_equal(invalid$stdout, "")
  expect_match(invalid$stderr, "used together")
  expect_no_match(invalid$stderr, "SYNTHETIC|\\.env")

  loaded <- run_script(PAST_WEEK, unreadable)
  expect_equal(loaded$status, 1L)
  expect_match(loaded$stderr, ".env lines must look like", fixed = TRUE)
  expect_no_match(loaded$stderr, "SYNTHETIC")
})

test_that("valid dates do not get past a disabled integration or a test run", {
  test_run <- c(SUPERSET_ENV = "test")
  # In a test run the .env file is not read, so what it says cannot matter.
  dotenv <- "SUPERSET_GARMIN_ENABLED=true"
  disabled <- run_script(PAST_WEEK, dotenv, test_run)
  expect_equal(disabled$status, 1L)
  expect_match(disabled$stderr, "disabled")

  invalid <- run_script(PAST_WEEK, dotenv, c(test_run, SUPERSET_GARMIN_ENABLED = "maybe"))
  expect_equal(invalid$status, 1L)
  expect_match(invalid$stderr, "must be true or false")

  key <- c(SUPERSET_GARMIN_ENABLED = "true", SUPERSET_GARMIN_API_KEY_FILE = local_key_file())
  enabled <- run_script(PAST_WEEK, dotenv, c(test_run, key))
  expect_equal(enabled$status, 1L)
  expect_match(enabled$stderr, "Test runs cannot contact Garmin")
  expect_equal(paste0(disabled$stdout, invalid$stdout, enabled$stdout), "")
})

# ---- Requests ---------------------------------------------------------------------

test_that("the chosen dates reach every operation", {
  server <- fake_garmin(historical_answers())
  run_check(WEEK, server)
  requests <- server$requests
  expect_length(requests, 7)
  expect_equal(requests[[1]]$query[c("startDate", "endDate", "limit")], list(
    startDate = "2028-02-26", endDate = "2028-03-03", limit = 5L
  ))
  expect_equal(requests[[2]]$query$startDate, "2028-02-26")
  expect_equal(requests[[3]]$path, "/activity-service/activity/9007199254741999")
  expect_equal(requests[[3]]$query, list())
  for (i in c(4, 6)) {
    expect_equal(requests[[i]]$query, list(startDate = "2028-02-26", endDate = "2028-03-03"))
  }
  expect_match(requests[[5]]$path, "/hrv/daily/2028-02-26/2028-03-03$")
  expect_match(requests[[7]]$path, "/weight/all/2028-02-26/2028-03-03$")
  expect_true(all(vapply(requests, function(r) r$method, "") == "GET"))
})

test_that("no activity detail is requested without a usable identifier in range", {
  detail <- function(list) {
    server <- fake_garmin(c(list(respond(list)), empty_answers))
    run <- run_check(WEEK, server)
    expect_false(any(grepl("/activity/", vapply(server$requests, function(r) r$path, ""))))
    run$report$activity_detail
  }
  empty <- run_check(WEEK, fake_garmin(empty_answers))
  expect_equal(empty$status, 0L)
  expect_equal(empty$report$activity_detail$outcome, "skipped")
  expect_equal(empty$report$activity_detail$reason, "no_activity_records")
  expect_null(empty$report$activity_detail$http_status)
  expect_false(empty$report$activity_detail$complete)

  for (id in c("null", "0", "-5", "1.5", '"SYNTHETIC/../x"')) {
    json <- sprintf('[{"activityId": %s, "startTimeLocal": "2028-02-27 08:00:00"}]', id)
    expect_equal(detail(json)$reason, "no_valid_activity_identifier")
  }
  expect_equal(
    detail('[{"activityId": 7, "startTimeLocal": "2029-02-27 08:00:00"}]')$reason,
    "no_valid_activity_identifier"
  )
})

test_that("only one activity is opened, and stopping at two pages is reported", {
  activity <- function(id) {
    sprintf('{"activityId": %d, "startTimeLocal": "2028-02-27 08:00:00"}', id)
  }
  page <- function(ids) respond(sprintf("[%s]", paste(activity(ids), collapse = ",")))
  server <- fake_garmin(c(
    list(page(1:5), page(6:10), respond(activity(1L))), empty_answers[-1]
  ))
  run <- run_check(WEEK, server)
  expect_length(server$requests, 7)
  list <- run$report$activity_list
  expect_equal(list[c("outcome", "reason", "complete", "records")], list(
    outcome = "ok", reason = "page_limit", complete = FALSE, records = 10L
  ))
  expect_equal(run$status, 2L)
})

test_that("requests stay bounded when everything goes wrong at once", {
  # Every read meets two temporary failures, a rejected token, two more temporary
  # failures, and then succeeds.
  good <- historical_answers()
  good[[2]] <- respond("[]")
  busy <- respond("", 503)
  answers <- unlist(lapply(good, function(answer) {
    list(busy, busy, respond("", 401), busy, busy, answer)
  }), recursive = FALSE)
  server <- fake_garmin(answers)
  expect_equal(run_check(WEEK, server)$status, 0L)
  expect_length(server$requests, 42)
  expect_equal(server$exchanges, 8L)
})

# ---- Stopping ---------------------------------------------------------------------

test_that("credential and rate problems end the run, and the rest is marked skipped", {
  stops <- function(answers, tokens, category, requests) {
    server <- fake_garmin(answers, tokens)
    run <- run_check(WEEK, server)
    expect_equal(run$status, 2L)
    expect_equal(outcomes(run), stats::setNames(
      c(category, rep("skipped", 5)), names(GARMIN_OPERATIONS)
    ))
    expect_equal(run$report$weight$reason, "stopped_after_failure")
    expect_length(server$requests, requests)
  }
  limited <- respond("", 429, "Retry-After" = "9999")
  stops(list(limited), NULL, "rate_limited", 1)
  stops(list(), list(limited), "rate_limited", 0)
  stops(list(), list(respond("", 401)), "authentication_failed", 0)
  stops(list(respond("", 401), respond("", 401)), NULL, "authentication_failed", 2)

  # Later in the run, and between two pages of activities.
  server <- fake_garmin(list(respond("[]"), limited))
  run <- run_check(WEEK, server)
  expect_equal(unname(outcomes(run)), c(
    "ok", "skipped", "rate_limited", "skipped", "skipped", "skipped"
  ))
  expect_equal(run$report$activity_detail$reason, "no_activity_records")
  between <- run_check(WEEK, fake_garmin(list(respond(fixture("activities_page_1")), limited)))
  expect_equal(between$report$activity_list[c("outcome", "reason", "complete", "records")], list(
    outcome = "rate_limited", reason = "interrupted", complete = FALSE, records = 2L
  ))
  expect_equal(between$report$activity_detail$reason, "stopped_after_failure")
})

test_that("other failures affect only their own operation", {
  answers <- list(
    respond("", 403), respond(fixture("historical_sleep")), respond("{}"), respond("", 404),
    respond("[]")
  )
  run <- run_check(WEEK, fake_garmin(answers))
  expect_equal(unname(outcomes(run)), c(
    "authorization_denied", "skipped", "ok", "invalid_response", "not_found", "ok"
  ))
  expect_equal(run$report$activity_list$http_status, 403L)
  expect_equal(run$report$activity_detail$reason, "activity_list_failed")
  expect_equal(run$status, 2L)
})

test_that("an unusable key is reported once, without its location", {
  path <- local_key_file(mode = "0644")
  client <- test_client(fake_garmin(), key_file = path)
  run <- run_garmin_check(WEEK, function() client, TODAY)
  expect_equal(run$status, 2L)
  expect_match(run$output, "credential_invalid")
  expect_no_match(run$output, "garmin-key|SYNTHETIC")
})

# ---- The report -------------------------------------------------------------------

test_that("the historical week separates empty, valid and invalid records", {
  run <- run_check(WEEK, fake_garmin(historical_answers()))
  expect_equal(run$status, 0L)
  expect_null(run$error)
  report <- run$report
  expect_equal(names(report), names(GARMIN_OPERATIONS))
  counts <- function(operation) {
    unlist(report[[operation]][c("records", "valid_records", "invalid_records")],
      use.names = FALSE
    )
  }
  expect_equal(counts("activity_list"), c(3, 1, 2))
  expect_equal(report$activity_list$issues, list("type:activityId" = 1L, "type:distance" = 1L))
  expect_equal(counts("activity_detail"), c(1, 1, 0))
  expect_equal(counts("sleep_daily"), c(2, 1, 1))
  expect_equal(counts("hrv_daily"), c(0, 0, 0))
  expect_equal(counts("daily_summary"), c(1, 1, 0))
  expect_equal(report$hrv_daily$http_status, 204L)
  expect_equal(report$weight$http_status, 200L)
  expect_true(all(vapply(report, function(r) r$complete, logical(1))))

  # Null, missing and present are three different things.
  sleep <- report$sleep_daily
  expect_equal(sleep$fields$avgHeartRate, list("null" = 1L))
  expect_equal(sleep$fields$sleepTimeSeconds, list(character = 1L, integer = 1L))
  expect_equal(sleep$missing$avgHeartRate, 1L)
  expect_equal(sleep$missing$deepSleepSeconds, 2L)
  expect_null(sleep$missing$calendarDate)
  expect_equal(sleep$withheld, list("userId"))
  expect_equal(report$daily_summary$fields$heartRate, list("null" = 1L))
  expect_null(report$activity_detail$missing$summaryDTO)
  expect_equal(report$weight$missing, structure(list(), names = character()))
})

test_that("the report holds no value, date, identifier, name or undocumented key", {
  run <- run_check(WEEK, fake_garmin(historical_answers()))
  private <- paste0(
    "SYNTHETIC|2028|2030|9007199|2002|3003|3004|4004|31313|12121|141\\.5|1717|25252|26262|",
    "3\\.25|4\\.75|7171|Etc/|running|611"
  )
  expect_no_match(run$output, private)
  list <- run$report$activity_list
  expect_equal(list$fields[["(undocumented)"]], list(character = 1L))
  expect_equal(list$fields[["splitSummaries[].(undocumented)"]], list(integer = 1L))
  expect_true(all(c("(undocumented)", "startLatitude", "ownerFullName") %in% list$withheld))
  expect_match(run$output, "summaryDTO.averageHR", fixed = TRUE)
})

test_that("provider errors that echo secrets or data do not reach the output", {
  echo <- function(status) {
    function(request) {
      body <- sprintf('{"SYNTHETIC": "%s", "note": "SYNTHETIC note"}', request$authorization)
      respond(body, status, "SYNTHETIC-header" = "SYNTHETIC")
    }
  }
  for (status in c(200, 302, 400, 401, 403, 404, 429, 500)) {
    run <- run_check(WEEK, fake_garmin(rep(list(echo(status)), 40)))
    expect_no_match(paste(run$output, run$error), "SYNTHETIC|Bearer|ApiKey")
    expect_length(run$report, 6)
  }
  crash <- fake_garmin(list(function(request) stop("SYNTHETIC ", request$authorization)))
  run <- run_check(WEEK, crash)
  expect_equal(run$status, 1L)
  expect_null(run$output)
  expect_match(run$error, "No details are shown")
})

test_that("every checked field is a documented one, and unknown names are masked", {
  checked <- unlist(lapply(GARMIN_OPERATIONS, function(o) strsplit(names(o$fields), ".", TRUE)))
  expect_true(all(checked %in% GARMIN_DOCUMENTED_FIELDS))
  expect_true(all(grepl("^[A-Za-z0-9_]+$", GARMIN_DOCUMENTED_FIELDS)))
  payload <- list("2030-01-01" = list(distance = 1), calories = NULL, SyntheticHome = 1)
  odd <- describe_fields(payload)
  expect_equal(odd, list(
    "(undocumented).distance" = "numeric", calories = "null", "(undocumented)" = "numeric"
  ))
})

test_that("the check writes no file and cannot reach a database", {
  dir <- local_dir()
  answers <- historical_answers()
  server <- fake_garmin(answers)
  withr::with_dir(dir, expect_equal(run_check(WEEK, server)$status, 0L))
  expect_equal(list.files(dir, all.files = TRUE, no.. = TRUE), character())
  code <- unlist(lapply(
    list.files(file.path(backend_root, "R", "integrations"), recursive = TRUE, full.names = TRUE),
    readLines
  ))
  code <- code[!grepl("^\\s*#", code)]
  expect_false(any(grepl("DBI|RSQLite|with_database|writeLines|writeBin|saveRDS|\\bfile\\(", code)))
})
