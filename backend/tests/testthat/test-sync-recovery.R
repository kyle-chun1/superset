# Gate 8: an execution may end at any point. The next one brings the same result as if nothing
# had happened, and counts every request that may have been sent.

test_that("G8 after each single commit of an execution, the next one completes the work", {
  s <- local_sync(settings = list())
  add_story(s)
  # A copy of the database after every commit is what a crash at that point leaves behind. What
  # was not committed is gone, which test-persistence-concurrency.R shows with killed processes.
  folder <- local_dir()
  points <- list()
  original <- ingest_transaction
  local_constant("ingest_transaction", function(con, fn) {
    outermost <- !RSQLite::sqliteIsTransacting(con)
    result <- original(con, fn)
    if (outermost) {
      path <- file.path(folder, sprintf("%03d.sqlite", length(points) + 1))
      DBI::dbExecute(s$con, "VACUUM INTO ?", params = list(path))
      points[[length(points) + 1]] <<- list( # nolint: assignment_linter.
        path = path, wall = s$time$wall, up = s$time$up, sent = s$provider$count()
      )
    }
    result
  })
  expect_equal(s$run("incremental")$state, "finished")
  assign("ingest_transaction", original, globalenv())
  expected <- sync_content(s)
  expect_equal(recording_state(s)$outcome, "partially_verified")
  expect_gt(length(points), 40)

  recover <- function(point) {
    Sys.chmod(point$path, "0600")
    copy <- DBI::dbConnect(RSQLite::SQLite(), point$path)
    DBI::dbGetQuery(copy, "PRAGMA journal_mode = WAL")
    DBI::dbDisconnect(copy)
    store <- open_store(point$path)
    after <- local_sync(settings = list(), now = point$wall + 181, store = store)
    after$time$up <- point$up + 181
    add_story(after)
    # Conservative: at least everything that was sent is counted.
    counted <- nrow(requests_table(after))
    expect_gte(counted, point$sent)
    expect_lte(counted, point$sent + 1)
    expect_equal(after$run("incremental")$state, "finished")
    expect_equal(sync_content(after), expected, info = basename(point$path))
    expect_equal(nrow(requests_table(after)) - counted, after$provider$count())
    expect_sound_sync(after)
    unlink(point$path)
  }
  for (point in points) recover(point)
})

test_that("G8.8 only folders of ended executions are removed", {
  s <- local_sync(settings = list())
  foreign <- file.path(s$base, c("notes", "superset-something", "recording"))
  for (path in foreign) dir.create(path)
  writeLines("keep", file.path(foreign, "file.txt")[1])
  left <- open_workspace(s$base, file.path(backend_root, ".."))
  writeLines("PRIVATE-MARKER", left$file)
  Sys.setFileTime(left$path, Sys.time() - 2 * DAY)
  s$run("incremental")
  expect_true(all(dir.exists(foreign)))
  expect_equal(readLines(file.path(foreign, "file.txt")[1]), "keep")
})

test_that("G8.10 a broken file does not stop the others", {
  s <- local_sync(settings = list())
  s$provider$add(
    invented_activity(1, "2030-06-14 12:00:00", refuse = "fit_malformed"),
    invented_activity(2, "2030-06-13 12:00:00")
  )
  expect_equal(s$run("incremental")$state, "finished")
  expect_equal(recording_state(s)$identity_key, "id:2")
  found <- work_table(s, "kind = 'recording'")
  expect_equal(sort(found$state), c("completed", "review"))
  # It is not tried again by itself.
  s$time$pass(DAY)
  s$run("incremental")
  expect_equal(s$provider$count("activity_file"), 2)
})

test_that("G8.10 without the decoder everything else goes on, and files wait", {
  s <- local_sync(settings = list())
  add_story(s)
  s$decoder_available <- FALSE
  s$run("incremental")
  expect_equal(count_rows(s, "core_activities"), 1)
  expect_equal(s$provider$count("activity_file"), 0)
  expect_equal(sync_state(s)$work$ready, 1)
  s$decoder_available <- TRUE
  s$run("incremental")
  expect_equal(recording_state(s)$outcome, "partially_verified")
})

test_that("G8.11 and G8.12 a problem of the installation stops the execution, and it has an end", {
  # The numbers depend on when a new day begins.
  withr::local_envvar(TZ = "America/Los_Angeles")
  s <- local_sync(settings = list())
  add_story(s)
  run_sql(s, "CREATE TRIGGER broken BEFORE INSERT ON raw_records
    BEGIN SELECT RAISE(ABORT, 'PRIVATE-MARKER'); END")
  outcome <- s$run("incremental", domains = "daily")
  expect_equal(outcome[1:2], list(state = "failed", reason = "database_failure"))
  expect_equal(s$provider$count("daily_summary"), 1)
  expect_equal(count_rows(s, "raw_records"), 0)
  expect_false(any(sql(s, "SELECT completed_at IS NOT NULL AS done FROM sync_coverage")$done == 1))
  # Five attempts with growing waits, also when a new day begins in between. Then it has failed,
  # and only the days that are new are asked for, once each.
  asked <- vapply(1:20, function(i) {
    s$time$pass(6 * 3600)
    s$run("incremental", domains = "daily")
    s$provider$count("daily_summary")
  }, 1)
  expect_equal(asked[1:8], c(2, 3, 4, 4, 4, 5, 5, 6))
  expect_equal(diff(asked[seq(8, 20, by = 4)]), rep(1, 3))
  expect_equal(sync_state(s)$work$failed, 1)
  expect_no_match(paste(unlist(work_table(s)), collapse = " "), "PRIVATE-MARKER")
  # Repaired, the owner tries again.
  run_sql(s, "DROP TRIGGER broken")
  s$run("incremental", domains = "daily", retry = TRUE)
  expect_equal(count_rows(s, "core_daily_health"), 1)
  expect_sound_sync(s)
})
