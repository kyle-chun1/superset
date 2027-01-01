# Gate 10: the status says what is so, in every state, and matches the contract.

contract <- yaml::read_yaml(file.path(backend_root, "..", "contracts", "openapi.yaml"))

# The answer of the API, checked against the contract each time.
shown <- function(s) {
  api <- build_api(function() TRUE, garmin_disabled, function() sync_state(s), access = OWNER)
  response <- send_request(api, "GET", "/api/v1/sync/status")
  expect_equal(response$status, 200)
  body <- jsonlite::parse_json(response$body)
  expect_conforms(body, list(`$ref` = "#/components/schemas/SyncStatus"), contract)
  expect_no_match(response$body, "id:|PRIVATE|SYNTHETIC|/Users|/private|/tmp")
  expect_false(grepl(FAKE_KEY, response$body, fixed = TRUE))
  body
}
domain <- function(status, operation) {
  Filter(function(d) d$operation == operation, status$domains)[[1]]
}

test_that("G10.6 a database without any synchronization says so", {
  s <- local_sync(settings = list())
  found <- shown(s)
  expect_equal(found$state, "never_run")
  expect_null(found$last_run)
  expect_null(found$last_success_at)
  expect_equal(found$backfill$state, "not_configured")
  expect_equal(found$domains[[1]]$days_complete, 0)
  # An earlier import without a synchronization is not coverage.
  save_list(s, 0)
  normalize(s)
  expect_equal(shown(s)$activities$stored, 1)
  expect_equal(shown(s)$state, "never_run")
  s$settings <- list(history_start = "2030-01-01")
  expect_equal(
    shown(s)$backfill[c("state", "days_done")], list(state = "not_started", days_done = 0L)
  )
})

test_that("G10.7 a running one is running, and one that has died is not", {
  s <- local_sync()
  s$own(function(sync) {
    found <- shown(s)
    expect_equal(found$state, "running")
    expect_null(found$last_run$finished_at)
    expect_null(found$last_success_at)
  })
  expect_equal(shown(s)$state, "finished")
  DBI::dbExecute(s$con, "UPDATE sync_runs SET state = 'running', finished_at = NULL")
  DBI::dbExecute(s$con, "UPDATE sync_coordinator SET held = 1, expires_at = ?",
                 params = list(s$time$wall + 100))
  expect_equal(shown(s)$state, "running")
  s$time$pass(101)
  expect_equal(shown(s)[c("state", "reason")], list(state = "interrupted", reason = "restart"))
})

test_that("G10.8, G10.9 and G10.13 a failure is shown and moves no time of success", {
  s <- local_sync(settings = list())
  s$run()
  success <- shown(s)$last_success_at
  expect_match(success, "^2030-06-15T12:")
  s$provider$answer <- function(request, number) {
    if (request$operation == "daily_summary") respond("", 404L)
  }
  s$time$pass(DAY)
  s$run()
  found <- shown(s)
  expect_equal(found$state, "finished")
  expect_equal(found$last_run$work_failed, 1)
  expect_equal(found$last_success_at, success)
  expect_equal(domain(found, "daily_summary")[c("newest_day_read", "days_failed")],
               list(newest_day_read = "2030-06-15", days_failed = 1L))
  expect_equal(domain(found, "sleep_daily")$newest_day_read, "2030-06-16")

  s$provider$answer <- function(request, number) respond("", 401L)
  s$time$pass(DAY)
  s$run()
  found <- shown(s)
  expect_equal(
    found[c("state", "reason")], list(state = "failed", reason = "authentication_failed")
  )
  expect_true(found$credential_refused)
  expect_equal(found$last_success_at, success)
})

test_that("G10.10 and G10.11 a used up budget and a cooldown are shown with their limits", {
  s <- local_sync(
    settings = list(history_start = "2030-01-01", run_requests = 4, hour_requests = 4)
  )
  s$run()
  found <- shown(s)
  expect_equal(found[c("state", "reason")], list(state = "suspended", reason = "budget"))
  expect_equal(found$budgets[[1]],
               list(category = "requests", hour_left = 0L, hour_limit = 4L, day_left = 246L,
                    day_limit = 250L))
  expect_null(found$last_success_at)
  expect_gt(found$work$ready, 0)

  t <- local_sync()
  t$provider$answer <- function(request, number) {
    if (number == 2) respond("", 429L, `retry-after` = "3600")
  }
  t$run()
  found <- shown(t)
  expect_equal(found[c("state", "reason", "cooldown_reason")],
               list(state = "suspended", reason = "cooldown", cooldown_reason = "rate_limited"))
  expect_equal(found$cooldown_until, utc_text(SYNC_NOW + 10 + 0.4 + 3600))
  t$time$pass(3700)
  expect_null(shown(t)$cooldown_until)
})

test_that("G10.12 recordings and items that need the owner are counted", {
  s <- local_sync(settings = list())
  s$provider$add(
    invented_activity(1, "2030-06-14 12:00:00"),
    invented_activity(2, "2030-06-13 12:00:00", file_start = SYNC_NOW),
    invented_activity(3, "2030-06-12 12:00:00", file_elapsed = 20),
    invented_activity(4, "2030-06-11 12:00:00", file = FALSE),
    invented_activity(5, "2030-06-10 12:00:00", refuse = "fit_malformed"),
    invented_activity(6, "2030-06-09 12:00:00", sport = 3),
    invented_activity(7, "2030-06-08 12:00:00", sport = 1)
  )
  s$run()
  found <- shown(s)
  expect_equal(found$recordings, list(
    verified = 1L, partially_verified = 1L, review_required = 1L, conflict = 1L, unsupported = 1L,
    unchecked = 0L, outdated = 0L
  ))
  expect_equal(found$activities[c("stored", "with_detail", "with_file", "without_file")],
               list(stored = 7L, with_detail = 7L, with_file = 5L, without_file = 1L))
  expect_equal(
    found$work[c("failed", "review", "running")], list(failed = 1L, review = 1L, running = 0L)
  )
})

test_that("settings that are refused are shown, and nothing else is hidden by that", {
  s <- local_sync()
  s$run()
  found <- sync_status(s$con, list(settings = sync_settings(), problem = "PRIVATE"), s$time$clock)
  expect_false(found$settings_valid)
  expect_equal(found$state, "finished")
  expect_no_match(paste(unlist(found), collapse = " "), "PRIVATE")
})

test_that("reading the status changes nothing", {
  s <- local_sync()
  add_story(s)
  s$run()
  before <- lapply(
    stats::setNames(nm = table_names(s$con)), function(t) sql(s, "SELECT * FROM %s", t)
  )
  s$time$pass(40 * DAY)
  shown(s)
  after <- lapply(
    stats::setNames(nm = table_names(s$con)), function(t) sql(s, "SELECT * FROM %s", t)
  )
  expect_equal(after, before)
})
