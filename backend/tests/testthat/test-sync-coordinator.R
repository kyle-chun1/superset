# Gate 2: one owner, and a queue that neither loses nor repeats work.

# A second process that owns the synchronization of the same database until it is killed.
owner_process <- function(s, lease = NULL, env = parent.frame()) {
  in_background(s$path, function(con, ready, base, lease) {
    with_coordinator(con@dbname, sync_settings(), "full", function(sync) {
      if (!is.null(lease)) {
        DBI::dbExecute(con, "UPDATE sync_coordinator SET expires_at = ?", params = list(lease))
      }
      ready()
      Sys.sleep(60)
    }, base = base, source_root = "/")
  }, s$base, lease, env = env)
}
own_now <- function(s) {
  with_coordinator(s$path, sync_settings(), "full", identity, base = s$base, source_root = "/")
}

test_that("G2.1 only one process can own the synchronization", {
  s <- local_store() |> list2env()
  s$base <- local_base()
  other <- owner_process(s)
  expect_equal(own_now(s), list(state = "refused", reason = "already_running"))
  expect_equal(count_rows(s, "sync_runs"), 1)
  other$kill()
})

test_that("G2.2 of several processes that start together exactly one becomes the owner", {
  s <- local_store()
  base <- local_base()
  start <- as.numeric(Sys.time()) + 2.5
  processes <- lapply(1:3, function(i) {
    callr::r_bg(function(root, path, base, start) {
      source(file.path(root, "R", "load.R"))
      load_backend(root)
      Sys.sleep(max(0, start - as.numeric(Sys.time())))
      with_coordinator(path, sync_settings(), "full", function(sync) Sys.sleep(1.5),
                       base = base, source_root = "/")$state
    }, list(backend_root, s$path, base, start), env = c(SUPERSET_ENV = "test"))
  })
  states <- vapply(processes, function(p) {
    p$wait(20000)
    p$get_result()
  }, "")
  expect_equal(sort(states), c("finished", "refused", "refused"))
  expect_equal(sql(s, "SELECT fence, state FROM sync_runs"),
               data.frame(fence = 1L, state = "finished"))
})

test_that("G2.2 processes that ask at the same moment do not all give up", {
  # Asking for the lock takes a shared lock for a moment, which is enough to refuse somebody else.
  path <- file.path(local_base(), "lock")
  ready <- paste0(path, "-ready")
  other <- callr::r_bg(function(path, ready) {
    con <- DBI::dbConnect(RSQLite::SQLite(), path)
    DBI::dbExecute(con, "CREATE TABLE filled (x)")
    DBI::dbExecute(con, "BEGIN")
    DBI::dbGetQuery(con, "SELECT count(*) FROM filled")
    file.create(ready)
    Sys.sleep(0.4)
    DBI::dbDisconnect(con)
  }, list(path, ready))
  while (!file.exists(ready) && other$is_alive()) Sys.sleep(0.02)
  release <- take_process_lock(path)
  expect_type(release, "closure")
  # One that is held is still refused.
  expect_null(take_process_lock(path))
  release()
  other$wait(5000)
})

test_that("G2.3 whatever makes progress renews the lease", {
  s <- local_sync()
  s$own(function(sync) {
    # From the start of the test. Compared with the whole number of seconds since 1970, a
    # difference of some seconds would be within the tolerance.
    expires <- function() sql(s, "SELECT expires_at FROM sync_coordinator")[[1]] - SYNC_NOW
    write <- function() ingest_transaction(sync$con, function() NULL)
    expect_equal(expires(), 180)
    s$time$pass(9)
    write()
    expect_equal(expires(), 180)
    s$time$pass(1)
    write()
    expect_equal(expires(), 190)
    # A long wait is divided, so that the lease never runs out in it.
    pause(sync, 400)
    expect_equal(s$time$waits, rep(10, 40))
    expect_equal(expires(), 590)
  })
})

test_that("G2.4 and G2.5 an owner whose lease has run out can neither request nor save", {
  s <- local_sync()
  outcome <- s$own(function(sync) {
    request <- requester(sync, s$provider)
    batch <- start_batch(sync$con, sync$source_id, "daily_summary")
    expect_equal(request(), "sent")
    s$time$pass(180.5)
    expect_equal(request(), "lease_lost")
    expect_equal(s$provider$count(), 1)
    expect_error(
      ingest_page(sync$con, sync$rules, batch, daily_page(daily_day()), at(1)), class = "sync_stop"
    )
    # The recording layer goes through the same check.
    expect_error(normalize_batch(sync$con, sync$rules, batch), class = "sync_stop")
  })
  expect_equal(count_rows(s, "raw_records"), 0)
  expect_equal(count_rows(s, "sync_requests"), 1)
  # Nothing could be written, so the row still says running. The next owner corrects it.
  expect_equal(outcome$state, "finished")
  expect_equal(sql(s, "SELECT state FROM sync_runs")$state, "running")
  s$own(identity)
  expect_equal(sql(s, "SELECT state, stop_reason FROM sync_runs")[1, ],
               data.frame(state = "interrupted", stop_reason = "restart"))
})

test_that("G2.5 an owner that was replaced cannot save, even if the lease looks valid", {
  s <- local_sync()
  s$own(function(sync) {
    DBI::dbExecute(s$con, "UPDATE sync_coordinator SET fence = fence + 1")
    error <- expect_error(
      ingest_transaction(sync$con, function() {
        db_execute(sync$con, "DELETE FROM meta_sources")
      }), class = "sync_stop"
    )
    expect_equal(error$reason, "lease_lost")
  })
  expect_equal(count_rows(s, "meta_sources"), 1)
})

test_that("G2.6 a suspended owner keeps everybody out, even after its lease", {
  s <- local_store() |> list2env()
  s$base <- local_base()
  other <- owner_process(s, lease = as.numeric(Sys.time()) - 1000)
  other$suspend()
  # It could still have a request on its way and would continue when it wakes up.
  expect_equal(own_now(s), list(state = "refused", reason = "already_running"))
  other$resume()
  other$kill()
  other$wait(5000)
  expect_equal(own_now(s)$state, "finished")
  expect_equal(sql(s, "SELECT state FROM sync_runs")$state, c("interrupted", "finished"))
})

test_that("G2.7 without both proofs nothing starts", {
  s <- local_sync()
  # The other process is gone, but its lease is not over: its last request may still arrive.
  DBI::dbExecute(s$con, "UPDATE sync_coordinator SET held = 1, fence = 4, expires_at = ?",
                 params = list(SYNC_NOW + 1))
  expect_equal(s$run()[c("state", "reason")], list(state = "refused", reason = "lease_held"))
  expect_equal(s$provider$count(), 0)
  s$time$pass(1)
  expect_equal(s$run()$state, "finished")
  expect_equal(sql(s, "SELECT fence FROM sync_coordinator")$fence, 5)

  # A lock file that cannot be used is no permission either.
  t <- local_store() |> list2env()
  dir.create(paste0(t$path, ".sync-lock"))
  t$base <- local_base()
  expect_error(own_now(t))
  expect_equal(count_rows(t, "sync_runs"), 0)
})

test_that("G2.8 a kind of data that fails does not stop the others", {
  s <- local_sync()
  s$provider$days$daily_summary <- "2030-06-14"
  s$provider$answer <- function(request, number) {
    if (request$operation == "sleep_daily") respond("no", 403L)
  }
  expect_equal(s$run("incremental")$state, "finished")
  done <- work_table(s, "kind = 'window'")
  expect_equal(done$state[done$operation == "sleep_daily"], "failed")
  expect_equal(done$reason[done$operation == "sleep_daily"], "authorization_denied")
  expect_equal(done$state[done$operation != "sleep_daily"], rep("completed", 4))
  expect_equal(count_rows(s, "core_daily_health"), 1)
  # The provider refuses the kind as a whole, so the next execution does not ask again.
  before <- s$provider$count("sleep_daily")
  s$time$pass(DAY)
  s$run()
  expect_equal(s$provider$count("sleep_daily"), before)
  expect_sound_sync(s)
})

test_that("G2.9 what depends on a failed item fails too, and comes back with it", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
  s$provider$answer <- function(request, number) {
    if (request$operation == "activity_detail") respond("no", 404L)
  }
  s$run()
  found <- work_table(s, "identity_key IS NOT NULL")
  expect_equal(found$state, c("failed", "failed"))
  expect_equal(found$reason, c("not_found", "dependency_failed"))
  expect_equal(s$provider$count("activity_file"), 0)
  # Reading the list again neither repeats it nor leaves something waiting forever.
  s$time$pass(DAY)
  s$run()
  expect_equal(s$provider$count("activity_detail"), 1)
  expect_sound_sync(s)
  # The owner asks to try again.
  s$provider$answer <- function(request, number) NULL
  s$run(retry = TRUE)
  expect_equal(work_table(s, "identity_key IS NOT NULL")$state, c("completed", "completed"))
  expect_equal(recording_state(s)$outcome, "partially_verified")
  expect_sound_sync(s)
})

test_that("G2.10 a cycle of dependencies cannot be stored", {
  s <- local_sync()
  s$own(function(sync) {
    ingest_transaction(sync$con, function() {
      first <- add_activity(sync, "activity_detail", "id:1", "incremental", "2030-06-01")
      second <- add_activity(sync, "original_file", "id:1", "incremental", "2030-06-01", first)
      set <- function(id, parent) {
        db_execute(sync$con, "UPDATE sync_work SET depends_on = ? WHERE work_id = ?", parent, id)
      }
      expect_error(set(first, second), "CHECK")
      expect_error(set(first, first), "CHECK")
    })
  })
})

test_that("G2.11 the same work is in the queue once", {
  s <- local_sync()
  s$own(function(sync) {
    ingest_transaction(sync$con, function() {
      add <- function(...) add_activity(sync, "activity_detail", "id:1", ..., "2030-06-01")
      first <- add("backfill")
      expect_equal(add("backfill"), first)
      # Recent data can only raise the priority of what is waiting.
      expect_equal(add("incremental"), first)
      expect_equal(add("reconciliation"), first)
    })
  })
  expect_equal(work_table(s)$workload, "incremental")
})

test_that("G2.13 a selection does not go around a dependency", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
  s$run("incremental", domains = "activities")
  expect_equal(s$provider$count("activity_file"), 0)
  expect_equal(work_table(s, "kind = 'recording'")$state, "pending")
  s$run("incremental", domains = "recordings")
  expect_equal(s$provider$count("activity_file"), 1)
  expect_equal(s$provider$count("daily_summary"), 0)

  # Without its detail, a file waits, also if it is asked for by name.
  t <- local_sync()
  t$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
  t$provider$answer <- function(request, number) {
    if (request$operation == "activity_detail") respond("", 503L)
  }
  expect_equal(t$run("incremental", activities = "1")$state, "finished")
  expect_equal(t$provider$count("activity_file"), 0)
  t$run("incremental", domains = "recordings")
  expect_equal(t$provider$count("activity_file"), 0)
  expect_equal(work_table(t, "kind = 'recording'")$state, "pending")
})

test_that("G2.13 targeted activities are read alone and with every check", {
  s <- local_sync()
  s$provider$add(
    invented_activity(7, "2029-01-02 10:00:00"), invented_activity(8, "2029-01-03 10:00:00")
  )
  s$run("incremental", activities = "7")
  expect_equal(s$provider$log$operation, c("token_exchange", "activity_detail", "activity_file"))
  expect_equal(recording_state(s)$identity_key, "id:7")
  # One that the owner has deleted is not asked for.
  suppress(s, "activity", "id:8", 1)
  s$run("incremental", activities = "8")
  expect_equal(s$provider$count("activity_detail"), 1)
  expect_equal(work_table(s, "identity_key = 'id:8'")$reason, c("suppressed", "dependency_failed"))
  expect_sound_sync(s)
})

test_that("G2.14 and G2.15 a cancelled run keeps what it has, and the next one goes on", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 10:00:00"))
  s$provider$answer <- function(request, number) {
    if (number == 5) cancel_synchronization(s$path)
    NULL
  }
  outcome <- s$run()
  expect_equal(outcome[1:2], list(state = "cancelled", reason = "owner_request"))
  # The answer that was on its way is still saved, and nothing is requested after it.
  expect_equal(s$provider$count(), 5)
  done <- work_table(s, "state = 'completed'")
  expect_gt(nrow(done), 0)
  expect_equal(sql(s, "SELECT count(*) AS n FROM sync_work WHERE state = 'running'")$n, 0)
  s$provider$answer <- function(request, number) NULL
  expect_equal(s$run()$state, "finished")
  expect_equal(recording_state(s)$outcome, "partially_verified")
  # What was completed before is not read again, except the recent days of the new execution.
  again <- work_table(s, sprintf("work_id IN (%s)", paste(done$id, collapse = ",")))
  expect_equal(again$state, rep("completed", nrow(done)))
  expect_accounted(s)
  expect_sound_sync(s)
})
