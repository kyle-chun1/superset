# How long synchronization takes and what it needs, with invented data only:
#   Rscript tests/sync_benchmark.R activities 100   whole synchronizations until all is read
#   Rscript tests/sync_benchmark.R metadata 20000   single steps with a long queue and history
#
# The invented provider and clock of the tests are used, so waits take no time. The time of the
# invented provider itself is subtracted. Run it from the backend directory.
library(testthat)
Sys.setenv(TESTTHAT = "true")
setwd("tests/testthat")
for (file in list.files(".", "^helper")) source(file)
log_event <- function(...) invisible()

seconds <- function(code) system.time(code, gcFirst = FALSE)[["elapsed"]]
# Milliseconds for one call, from many.
each <- function(times, call) round(1000 * seconds(for (i in seq_len(times)) call()) / times, 2)
show <- function(...) {
  values <- list(...)
  cat(sprintf("%-36s %s\n", names(values), vapply(values, format, "", big.mark = ",")), sep = "")
}

whole_synchronizations <- function(count) {
  first <- as.Date("2030-06-15") - ceiling(count / 1.5)
  s <- local_sync(settings = list(history_start = format(first)))
  days <- format(first + (seq_len(count) - 1) %/% 1.5)
  for (i in seq_len(count)) {
    s$provider$add(invented_activity(i, sprintf("%s %02d:00:00", days[i], 8 + i %% 10)))
  }
  all_days <- format(seq(first, as.Date("2030-06-15"), by = 1))
  for (operation in names(s$provider$days)) s$provider$days[[operation]] <- all_days
  counted <- new.env()
  counted$invented <- 0
  counted$largest <- 0
  send <- s$provider$send
  s$provider$send <- function(request) {
    counted$invented <- counted$invented + seconds(answer <- send(request))
    answer
  }
  s$decode <- function(...) {
    size <- sum(file.size(list.files(s$base, recursive = TRUE, full.names = TRUE)))
    counted$largest <- max(counted$largest, size)
    synthetic_decoder(...)
  }
  decoded_file("a.zip")
  # The size of the log of the invented provider would otherwise dominate.
  runs <- 0
  total <- seconds(repeat {
    outcome <- s$run()
    runs <- runs + 1
    s$provider$log <- s$provider$log[0, ]
    s$time$pass(3 * 3600 + 60)
    if (outcome$state == "finished" && sync_state(s)$work$ready == 0) break
    if (runs > 400) stop("It does not end")
  })
  own <- total - counted$invented
  counts <- sql(s, "SELECT count(*) AS n, sum(category = 'file') AS files FROM sync_requests")
  work <- sql(s, "SELECT count(*) AS n FROM sync_work WHERE state = 'completed'")$n
  reads <- sql(s, "SELECT max(peak_memory_mib) AS memory FROM sync_runs")
  checked <- table(recording_state(s)$outcome)
  stopifnot(checked[["partially_verified"]] == count, count_rows(s, "core_activities") == count)
  size <- database_bytes(s$con)
  again <- seconds(s$run("local"))
  versions <- count_rows(s, "core_observation_versions")
  show(
    activities = count, executions = runs, requests = counts$n, files = counts$files,
    `items completed` = work, `seconds, without the provider` = round(own, 1),
    `requests per second` = round(counts$n / own, 1), `ms per item` = round(1000 * own / work, 1),
    `database MiB` = round(size / 2^20, 2),
    `database KiB per activity` = round(size / 1024 / count, 1),
    `peak memory MiB` = reads$memory, `largest temporary file bytes` = counted$largest,
    `seconds to interpret all again` = round(again, 1),
    `versions after that` = versions, `status ms` = each(5, function() sync_state(s))
  )
}

single_steps <- function(count) {
  s <- local_sync(settings = list(history_start = "2015-01-01"))
  growth <- database_bytes(s$con)
  ingest_transaction(s$con, function() {
    db_execute(s$con, "INSERT INTO sync_runs (run_id, fence, mode, state, started_at, finished_at)
      VALUES (1, 0, 'full', 'finished', ?, ?)", utc_text(SYNC_NOW - DAY), utc_text(SYNC_NOW - DAY))
    db_execute(s$con, "
      WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1)
      INSERT INTO sync_work (source_id, kind, operation, identity_key, workload, period_end, state,
                             created_at, updated_at)
      SELECT 1, 'detail', 'activity_detail', 'id:' || i,
             CASE i % 3 WHEN 0 THEN 'incremental' WHEN 1 THEN 'backfill' ELSE 'reconciliation' END,
             date('2030-06-15', '-' || (i % 4000) || ' days'),
             iif(i % 4 = 0, 'pending', 'completed'), ?2, ?2 FROM n", count, utc_text(SYNC_NOW))
    # As many requests as 30 days allow: 500 a day.
    db_execute(s$con, "
      WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 15000)
      INSERT INTO sync_requests (run_id, category, operation, workload, dispatched_at, counted_at,
                                 outcome)
      SELECT 1, 'json', 'activity_detail', 'backfill', ?1, ?2 - i * 172.8, 'ok'
      FROM n", utc_text(SYNC_NOW), SYNC_NOW)
    for (operation in WINDOW_OPERATIONS) {
      db_execute(s$con, "
        WITH RECURSIVE n (i) AS (SELECT 8 UNION ALL SELECT i + 1 FROM n WHERE i < 5000)
        INSERT INTO sync_coverage (source_id, operation, local_date, completed_at, completed_on,
                                   records, attempted_at, outcome)
        SELECT 1, ?1, date('2030-06-15', '-' || i || ' days'), ?2, '2030-06-15', 0, ?2, 'complete'
        FROM n", operation, utc_text(SYNC_NOW - 10 * DAY))
    }
  })
  growth <- database_bytes(s$con) - growth
  # Stored activities, whose details and files the status and the plan look for. 8,000 are 20 years
  # with more than one activity a day.
  activities <- min(count, 8000)
  ingest_transaction(s$con, function() {
    pipeline <- pipeline_version_id(s$con, s$rules)
    db_execute(s$con, "
      WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
      INSERT INTO core_observations (observation_id, domain, source_id, identity_key)
      SELECT i, 'activity', 1, 'id:' || i FROM n", activities)
    db_execute(s$con, "
      INSERT INTO core_observation_versions (observation_version_id, observation_id,
        version_number, cause, pipeline_version_id, created_at, snapshot_sha256, snapshot)
      SELECT observation_id, observation_id, 1, 'initial', ?, ?, printf('%064d', observation_id),
             '{}' FROM core_observations", pipeline, utc_text(SYNC_NOW))
    db_execute(s$con, "UPDATE core_observations SET current_version_id = observation_id")
    db_execute(s$con, "
      INSERT INTO core_activities
        (observation_id, activity_type, zone_basis, local_date, start_local)
      SELECT observation_id, 'running', 'none', day, day || 'T07:00:00' FROM (
        SELECT observation_id, date('2030-06-15', '-' || (observation_id % 5000) || ' days') AS day
        FROM core_observations)")
  })
  # The limits of a day are used up by these requests, so they are moved out of the way.
  run_sql(s, "UPDATE sync_requests SET counted_at = counted_at - 90000")
  s$time$clock$sleep <- function(seconds) s$time$pass(seconds)
  s$own(function(sync) {
    sync$left_over <- 0
    add <- function(i) {
      ingest_transaction(sync$con, function() {
        add_activity(sync, "activity_detail", paste0("id:9", i), "backfill", "2030-06-01")
      })
    }
    i <- 0
    show(
      `items in the queue` = count, `activities stored` = activities,
      `days with coverage` = count_rows(s, "sync_coverage"),
      `requests kept` = count_rows(s, "sync_requests"),
      `MiB for all of this` = round(growth / 2^20, 2),
      `ms to add an item` = each(200, function() add(i <<- i + 1)),
      `ms to add 100 in one transaction` = each(5, function() {
        ingest_transaction(sync$con, function() {
          for (k in 1:100) {
            i <<- i + 1
            add_activity(sync, "activity_detail", paste0("id:8", i), "backfill", "2030-06-01")
          }
        })
      }),
      `ms to choose the next item` = each(50, function() next_provider(sync)),
      `ms to plan the next windows` = each(5, function() {
        sync$nothing_due <- character()
        sync$planned_windows <- integer()
        plan_next(sync)
      }),
      `ms to find the missing days` = each(10, function() missing_days(sync, "sleep_daily")),
      `ms to find files to check` = each(3, function() {
        # Without keeping the new items, so that each call finds the same.
        tryCatch(ingest_transaction(sync$con, function() {
          plan_activities(sync, "original_file")
          stop("undo")
        }), error = function(e) NULL)
      })
    )
    request <- requester(sync, list(send = function(request) respond("[]")))
    show(`ms to permit, count and record` = each(60, function() stopifnot(request() == "sent")))
  })
  show(`ms for the status` = each(5, function() sync_state(s)))
  DBI::dbExecute(s$con, "UPDATE sync_work SET state = 'running' WHERE work_id % 40 = 4")
  open <- sql(s, "SELECT count(*) AS n FROM sync_work WHERE state = 'running'")$n
  show(
    `items that a dead owner left` = open,
    `ms to take over from it` = each(1, function() s$own(identity))
  )
}

args <- commandArgs(trailingOnly = TRUE)
count <- as.integer(args[2])
switch(args[1], activities = whole_synchronizations(count), metadata = single_steps(count))
