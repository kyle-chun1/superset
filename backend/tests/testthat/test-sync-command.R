# The command: what it accepts, what it refuses, and what it prints.

TODAY_LIVE <- c("--live", "--incremental")

test_that("arguments are checked completely, and a message never repeats one", {
  request <- function(...) parse_sync_arguments(c(...))$request
  expect_equal(parse_sync_arguments("--status")$action, "status")
  expect_equal(parse_sync_arguments("--cancel")$action, "cancel")
  expect_equal(parse_sync_arguments("--help")$action, "help")
  expect_equal(request("--live")$mode, "full")
  expect_equal(request("--live", "--incremental")$mode, "incremental")
  expect_equal(request("--backfill", "--live")$mode, "backfill")
  expect_equal(request("--live", "--reconcile", "--only", "sleep,hrv"),
               list(mode = "reconciliation", domains = c("sleep", "hrv"), list_file = NULL,
                    retry = FALSE, if_due = FALSE))
  expect_equal(request("--revalidate", "--retry"),
               list(mode = "local", domains = NULL, list_file = NULL, retry = TRUE,
                    if_due = FALSE))
  expect_true(request("--live", "--if-due")$if_due)
  expect_equal(request("--stage", "G2", "--retry"),
               list(mode = "backfill", stage = "G2", retry = TRUE))
  expect_equal(request("--stage", "G1")$mode, "incremental")
  targeted <- request("--live", "--activities", "SYNTHETIC-path", "--only", "recordings")
  expect_equal(targeted$list_file, "SYNTHETIC-path")
  expect_equal(targeted$mode, "incremental")

  refused <- list(
    character(), "SECRET", c("--live", "SECRET"), c("--live", "--live"), c(
      "--live", "--revalidate"
    ),
    c("--status", "--live"), c("--incremental"), c("--revalidate", "--backfill"),
    c("--live", "--backfill", "--incremental"), c("--live", "--only"), c(
      "--live", "--only", "SECRET"
    ),
    c("--live", "--only", "sleep,sleep"), c("--live", "--only", ""), c(
      "--live", "--only", "--retry"
    ),
    c("--live", "--only", "sleep", "--only", "hrv"), c("--revalidate", "--only", "sleep"),
    c("--live", "--backfill", "--activities", "SECRET"), c("--live", "--force"),
    c("--live", "--url=SECRET"), "--retry",
    "--stage", c("--stage", "SECRET"), c("--stage", "G7"), c("--live", "--stage", "G1"),
    c("--stage", "G1", "--only", "sleep"), c("--stage", "G1", "--activities", "SECRET"),
    c("--stage", "G1", "--backfill"), c("--stage", "G1", "--stage", "G2"),
    c("--revalidate", "--if-due")
  )
  for (args in refused) {
    error <- expect_error(parse_sync_arguments(args), class = "superset_config_error")
    expect_no_match(conditionMessage(error), "SECRET")
  }
})

# The whole command with a synthetic network.
command <- function(s, ..., authorized = TRUE, loaded = NULL, problem = NULL) {
  opened <- 0
  result <- run_sync_command(
    c(...),
    load = function() {
      opened <<- opened + 1 # nolint: assignment_linter.
      list(
        config = test_config(dirname(s$path)), garmin = garmin_settings(s$key_file),
        sync = list(settings = sync_settings(s$settings), problem = problem)
      )
    },
    migrations_dir, definitions_dir, file.path(backend_root, ".."), live_authorized = authorized,
    send = s$provider$send, clock = s$time$clock, decode = s$decode,
    check_decoder = function() TRUE, base = s$base
  )
  c(result, loaded = opened)
}
command_store <- function(env = parent.frame()) {
  s <- local_sync(env, settings = list(history_start = "2030-06-01"))
  expect_equal(test_config(dirname(s$path))$db_path, s$path)
  s
}
report <- function(result) jsonlite::parse_json(result$output)

test_that("a synchronization with Garmin is refused until the owner has approved it", {
  s <- command_store()
  expect_false(LIVE_SYNC_AUTHORIZED)
  expect_false(formals(run_sync_command)$live_authorized |> eval())
  for (args in list("--live", TODAY_LIVE, c("--live", "--activities", "SYNTHETIC"))) {
    result <- command(s, args, authorized = FALSE)
    expect_equal(result$status, 1L)
    expect_match(result$error, "not approved yet")
    # Before the settings, the key or the database.
    expect_equal(result$loaded, 0)
  }
  expect_equal(s$provider$count(), 0)
  expect_equal(count_rows(s, "sync_runs"), 0)
})

test_that("the same command serves every form of a synchronization", {
  s <- command_store()
  add_story(s)
  s$provider$add(invented_activity(2, "2030-06-13 12:00:00"))
  first <- command(s, "--live", "--only", "daily,activities")
  expect_equal(first$status, 0L)
  expect_equal(report(first)$execution$state, "finished")
  expect_equal(report(first)$status$last_run$mode, "full")
  expect_equal(s$provider$count("weight"), 0)
  expect_equal(s$provider$count("activity_file"), 0)

  # One activity by name, in a private list.
  list_file <- file.path(local_dir(), "list.txt")
  writeLines(c("# one", "2"), list_file)
  Sys.chmod(list_file, "0600")
  one <- command(s, "--live", "--activities", list_file, "--only", "recordings")
  expect_equal(one$status, 0L)
  expect_match(s$provider$paths("activity_file"), "/2$")
  Sys.chmod(list_file, "0644")
  expect_equal(command(s, "--live", "--activities", list_file)$status, 1L)

  sent <- s$provider$count()
  local <- command(s, "--revalidate")
  expect_equal(c(local$status, s$provider$count()), c(0, sent))
  expect_equal(report(local)$status$last_run$mode, "local")
  status <- command(s, "--status")
  expect_equal(names(report(status)), "status")
  expect_equal(s$provider$count(), sent)
  for (result in list(first, one, local, status)) {
    expect_no_match(result$output, "PRIVATE|SYNTHETIC|id:|/Users|/private|/var")
  }
})

test_that("the exit status tells a limit from a failure", {
  s <- command_store()
  s$settings$run_requests <- 3
  expect_equal(command(s, "--live")$status, 2L)
  s$settings$run_requests <- NULL
  s$provider$answer <- function(request, number) respond("", 401L)
  s$time$pass(3601)
  expect_equal(command(s, "--live")$status, 1L)
  # A second owner.
  DBI::dbExecute(s$con, "UPDATE sync_coordinator SET held = 1, expires_at = ?",
                 params = list(s$time$wall + 100))
  busy <- command(s, "--live")
  expect_equal(busy$status, 1L)
  expect_equal(report(busy)$execution$reason, "lease_held")
})

test_that("what is not in order is refused before anything is done", {
  s <- command_store()
  wrong <- command(s, "--live", problem = "The setting run_files must be a whole number")
  expect_equal(wrong[c("status", "error")],
               list(status = 1L, error = "The setting run_files must be a whole number"))
  missing <- list2env(as.list(s))
  missing$path <- file.path(local_dir(), "missing.sqlite")
  expect_match(suppressMessages(command(missing, "--status"))$error, "make db-init")
  expect_false(file.exists(missing$path))
  # An unknown error says nothing about itself.
  s$provider$answer <- function(request, number) stop("PRIVATE-MARKER")
  failed <- command(s, "--live")
  expect_equal(
    report(failed)$execution[c("state", "reason")],
    list(state = "failed", reason = "internal_error")
  )
  broken <- run_sync_command(
    "--status", function() stop("PRIVATE-MARKER"), migrations_dir, definitions_dir
  )
  expect_equal(broken$status, 1L)
  expect_no_match(paste(broken$error, failed$output, failed$error), "PRIVATE")
})

test_that("a request to stop reaches a running execution only", {
  s <- command_store()
  expect_match(command(s, "--cancel")$output, "No synchronization is running")
  s$own(function(sync) {
    expect_match(command(s, "--cancel")$output, "will stop soon")
    expect_error(check_not_cancelled(sync), class = "sync_stop")
  })
})

test_that("the real script works in a process of its own and refuses to go online", {
  config <- test_config(local_dir())
  initialize_database(config, migrations_dir)
  script <- function(...) {
    processx::run(
      file.path(R.home("bin"), "Rscript"), c("garmin_sync.R", ...), wd = backend_root,
      error_on_status = FALSE,
      env = c("current", SUPERSET_ENV = "test", SUPERSET_DB_PATH = config$db_path,
              SUPERSET_GARMIN_ENABLED = "true", SUPERSET_GARMIN_API_KEY_FILE = local_key_file())
    )
  }
  live <- script("--live")
  expect_equal(live$status, 1L)
  expect_match(live$stderr, "not approved yet")
  expect_equal(live$stdout, "")
  status <- script("--status")
  expect_equal(status$status, 0L)
  expect_equal(jsonlite::parse_json(status$stdout)$status$state, "never_run")
  local <- script("--revalidate")
  expect_equal(local$status, 0L)
  expect_equal(jsonlite::parse_json(local$stdout)$execution$state, "finished")
  expect_match(local$stderr, "synchronization_ended")
})

test_that("an execution that is not due yet does nothing, and missed ones are not made up for", {
  s <- local_sync()
  due <- function() sync_is_due(s$con, s$time$wall)
  expect_true(due())
  s$run("incremental")
  expect_true(due()) # only a complete execution counts
  s$run()
  expect_false(due())
  s$time$pass(5 * 3600)
  expect_false(due())
  s$time$pass(3600)
  expect_true(due())
  # Two days without the computer are one execution.
  s$time$pass(2 * DAY)
  expect_true(due())
  s$run()
  expect_false(due())
  # A clock that was ahead must not stop everything for a long time.
  s$time$pass(-DAY)
  expect_true(due())
})

test_that("the owner can leave kinds of data out, and only the owner", {
  s <- local_sync(settings = list(
    history_start = "2030-06-01", excluded_domains = list("body", "sleep")
  ))
  s$provider$days$daily_summary <- "2030-06-14"
  s$run()
  expect_false(any(c("weight", "sleep_daily") %in% s$provider$log$operation))
  found <- sync_state(s)
  # A success for what is wanted, and it says what is not part of it.
  expect_false(is.na(found$last_success_at))
  expect_equal(as.character(found$excluded_domains), c("body", "sleep"))
  state <- stats::setNames(found$domains$availability, found$domains$operation)
  expect_equal(state[["weight"]], "excluded")
  expect_equal(state[["daily_summary"]], "available")
  expect_equal(found$backfill$state, "complete")
  refused <- command(s, "--live", "--only", "body")
  expect_match(refused$error, "excluded in the settings")

  # A refusal and a failure are something else, and change no setting.
  t <- local_sync()
  t$provider$answer <- function(request, number) {
    if (request$operation == "weight") return(respond("", 403L))
    if (request$operation == "hrv_daily") respond("", 503L)
  }
  t$run()
  found <- sync_state(t)
  state <- stats::setNames(found$domains$availability, found$domains$operation)
  expect_equal(state[["weight"]], "refused")
  expect_equal(state[["hrv_daily"]], "temporarily_unavailable")
  expect_length(found$excluded_domains, 0)
  expect_true(is.na(found$last_success_at))
  for (bad in list(list("x"), list("body", "body"), as.list(names(SYNC_DOMAINS)), 5)) {
    expect_error(sync_settings(list(excluded_domains = bad)), class = "superset_config_error")
  }
})
