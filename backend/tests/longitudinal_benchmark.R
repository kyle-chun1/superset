# How Superset behaves with ten years of data. Invented data only, and never in CI:
#   Rscript tests/longitudinal_benchmark.R FOLDER 100000
#
# FOLDER is an empty or earlier folder of this benchmark. Each call lets the database in it grow
# to the stated number of recorded samples, measures, and prints JSON. Run it from the backend
# directory with growing numbers, and look at the result and the free space before the next one.
#
# What is stored goes through the functions of the application, except for the decoder, whose
# results are invented here, and the history of synchronization, which is written directly.
#
# The work happens in a second process. This one watches it and everything it starts, twice a
# second, and ends it at a limit. So a limit can be exceeded for a moment.

LIMITS <- list(memory_mib = 4096, storage_gib = 20, seconds = 3600, free_gib = 10, free_part = 0.15)
SAMPLES_EACH <- 5000L
ACTIVITIES_FULL <- 4000L
LAST_DAY <- as.Date("2030-06-14")
DAYS <- 3650L

# ---- The process that watches ------------------------------------------------------------------

supervise <- function(folder, samples) {
  free <- function() {
    found <- strsplit(trimws(system2("df", c("-k", shQuote(folder)), stdout = TRUE)[2]), " +")[[1]]
    c(total = as.numeric(found[2]), free = as.numeric(found[4])) / 2^20
  }
  number <- function(command, args) {
    text <- tryCatch(system2(command, args, stdout = TRUE, stderr = FALSE), error = function(e) "")
    suppressWarnings(as.numeric(sub("^.* ", "", c(text, NA)[1])))
  }
  needed <- max(LIMITS$free_gib, LIMITS$free_part * free()[["total"]])
  # Twice what the database will need, for its copies.
  expected <- 1 + 4 * samples * 90 / 2^30
  if (free()[["free"]] - expected < needed) stop("Not enough free space for this stage")

  out <- tempfile()
  process <- processx::process$new(
    file.path(R.home("bin"), "Rscript"),
    c("tests/longitudinal_benchmark.R", "work", folder, format(samples, scientific = FALSE)),
    env = c("current", SUPERSET_ENV = "test", TESTTHAT = "true"), stdout = out, stderr = "2>&1"
  )
  on.exit(process$kill_tree())
  peak <- list(memory_mib = 0, storage_gib = 0, processes = 0, cpu_cores = 0)
  thermal <- 0
  pressure <- 0
  under_pressure <- 0
  problem <- NULL
  began <- Sys.time()
  cpu_before <- 0
  turn <- 0
  while (process$is_alive() && is.null(problem)) {
    Sys.sleep(0.5)
    turn <- turn + 1
    tree <- tryCatch({
      root <- process$as_ps_handle()
      c(list(root), ps::ps_children(root, recursive = TRUE))
    }, error = function(e) list())
    memory <- sum(vapply(tree, function(one) {
      tryCatch(ps::ps_memory_info(one)[["rss"]], error = function(e) 0)
    }, 0)) / 2^20
    peak$memory_mib <- max(peak$memory_mib, memory)
    peak$processes <- max(peak$processes, length(tree))
    if (memory > LIMITS$memory_mib) problem <- "memory"
    if (as.numeric(Sys.time() - began, units = "secs") > LIMITS$seconds) problem <- "time"
    if (turn %% 10 == 0) {
      files <- list.files(folder, recursive = TRUE, all.files = TRUE, full.names = TRUE)
      storage <- sum(file.size(files), na.rm = TRUE) / 2^30
      peak$storage_gib <- max(peak$storage_gib, storage)
      cpu <- sum(vapply(tree, function(one) {
        tryCatch(sum(ps::ps_cpu_times(one)[c("user", "system")]), error = function(e) 0)
      }, 0))
      if (cpu > cpu_before) peak$cpu_cores <- max(peak$cpu_cores, (cpu - cpu_before) / 5)
      cpu_before <- cpu
      if (storage > LIMITS$storage_gib) problem <- "storage"
      if (free()[["free"]] < needed) problem <- "free space"
      # On macOS: 0 nominal, 1 moderate, 2 heavy and more. And 1 normal, 2 warning, 4 critical.
      heat <- number("notifyutil", c("-g", "com.apple.system.thermalpressurelevel"))
      thermal <- max(thermal, heat, na.rm = TRUE)
      level <- number("sysctl", c("-n", "kern.memorystatus_vm_pressure_level"))
      pressure <- max(pressure, level, na.rm = TRUE)
      under_pressure <- if (isTRUE(level > 1)) under_pressure + 1 else 0
      if (thermal >= 2) problem <- "heat"
      if (under_pressure >= 3) problem <- "memory pressure of the system"
    }
  }
  process$kill_tree()
  cat(readLines(out, warn = FALSE), sep = "\n")
  cat(jsonlite::toJSON(list(
    stopped_because_of = problem, exit_status = process$get_exit_status(),
    seconds = as.numeric(Sys.time() - began, units = "secs"), peak = peak,
    highest_thermal_level = thermal, highest_memory_pressure = pressure,
    free_gib_after = free()[["free"]], free_gib_needed = needed
  ), auto_unbox = TRUE, pretty = TRUE, digits = 2, null = "null"), "\n")
  if (!is.null(problem) || !identical(process$get_exit_status(), 0L)) quit(status = 1)
}

# ---- Invented data -----------------------------------------------------------------------------

activity_day <- function(i) LAST_DAY - ((i * 37L) %% DAYS)
activity_start <- function(i) {
  as.POSIXct(paste(activity_day(i), sprintf("%02d:%02d:00", 6 + i %% 12, i %% 60)), tz = "UTC")
}

# As the decoder would return it. The same number always gives the same recording.
invented_recording <- function(i, policy) {
  set.seed(i)
  n <- SAMPLES_EACH
  steps <- sample(c(1L, 1L, 1L, 1L, 1L, 1L, 2L, 3L, 6L), n - 1, replace = TRUE)
  time <- as.integer(activity_start(i)) - FIT_EPOCH + c(0, cumsum(steps))
  walk <- function(from, by, low, high) {
    round(pmin(high, pmax(low, from + cumsum(stats::rnorm(n, 0, by)))))
  }
  field <- function(values, gap = NULL) {
    if (is.null(gap)) {
      return(list(values = values))
    }
    values[seq(gap[1], length.out = gap[2])] <- NA
    list(invalid = matrix(gap, 1), values = values)
  }
  speed <- walk(3000, 20, 500, 6000)
  distance <- round(cumsum(c(0, steps) * speed) / 10)
  samples <- list(
    timestamp = field(time), heart_rate = field(walk(140, 1, 60, 200), c(100L, 40L)),
    distance = field(distance), enhanced_speed = field(speed),
    enhanced_altitude = field(walk(3000, 1, 2500, 5000)),
    cadence = field(walk(85, 0.5, 60, 110), c(2000L, 15L)),
    power = field(walk(250, 4, 50, 500))
  )
  first <- seq(1, n, by = 1000)
  last <- pmin(first + 1000, n)
  elapsed <- (time[last] - time[first]) * 1000
  laps <- list(
    start_time = field(time[first]), timestamp = field(time[last]),
    total_elapsed_time = field(elapsed), total_timer_time = field(elapsed),
    total_distance = field(distance[last] - distance[first])
  )
  # What this watch does not record.
  complete <- function(fields, kind, rows) {
    others <- setdiff(names(policy[[kind]]$fields), names(fields))
    fields[others] <- list(list(absent = matrix(c(1L, rows), 1)))
    fields
  }
  list(error = NULL, report = list(
    parser_version = "7.2.0",
    recording = list(
      field_table = "21.171", protocol = "2.0", profile = "21.186", sessions = 1L,
      unsupported = character(), unlisted_fields = 3L,
      blocks = list(
        samples = list(rows = n, fields = complete(samples, "samples", n)),
        laps = list(rows = length(first),
                    fields = complete(laps, "laps", length(first))),
        timer_events = list(rows = 2L, fields = list(
          timestamp = field(time[c(1, n)]), event = field(c(0, 0)), event_type = field(c(0, 4))
        ))
      )
    )
  ), elapsed = time[n] - time[1], distance = distance[n] / 100)
}

activity_fields <- function(i, recording, detail, extra = 0) {
  start <- activity_start(i)
  common <- list(
    distance = format(recording$distance + extra, nsmall = 2), duration = recording$elapsed,
    elapsedDuration = recording$elapsed, averageHR = 140
  )
  text <- quoted(format(start, "%Y-%m-%d %H:%M:%S"))
  if (!detail) {
    return(do.call(json_object, c(list(
      activityId = i, activityName = quoted(paste("Synthetic", i)),
      activityType.typeKey = quoted(if (i %% 5 == 0) "trail_running" else "running"),
      startTimeLocal = text, startTimeGMT = text
    ), common)))
  }
  names(common) <- paste0("summaryDTO.", names(common))
  do.call(json_object, c(list(
    activityId = i, activityName = quoted(paste("Synthetic", i)),
    activityTypeDTO.typeKey = quoted(if (i %% 5 == 0) "trail_running" else "running"),
    timeZoneUnitDTO.timeZone = quoted("UTC"),
    summaryDTO.startTimeLocal = text, summaryDTO.startTimeGMT = text
  ), common))
}

add_activity_data <- function(store, fit, i) {
  recording <- invented_recording(i, fit$policy)
  ids <- ingest(store, "activity_list", json_list(activity_fields(i, recording, FALSE)), 0)
  normalize_batch(store$con, store$rules, ids[["batch_id"]])
  # Every tenth was changed at its source later.
  times <- if (i %% 10 == 0) 1:2 else 1
  for (time in times) {
    if (time == 2) {
      ids <- ingest(store, "activity_list", json_list(
        activity_fields(i, recording, FALSE, 1)
      ), 2)
    }
    ids <- ingest(store, "activity_detail", activity_fields(i, recording, TRUE, time - 1), time)
    normalize_batch(store$con, store$rules, ids[["batch_id"]])
  }
  batch <- start_batch(store$con, store$source_id, "original_file")
  saved <- ingest_original_file(
    store$con, fit, batch, as.character(i), "invented", at(5), decode = function(...) recording
  )
  stopifnot(saved$status == "added")
  finish_batch(store$con, batch, "complete")
  outcome <- normalize_recordings(store$con, fit, batch)$outcome
  stopifnot(outcome == "created")
}

add_background <- function(store) {
  days <- format(seq(LAST_DAY, by = -1, length.out = DAYS))
  for (part in split(days, ceiling(seq_along(days) / 200))) {
    ids <- ingest(store, "daily_summary", do.call(daily_page, lapply(part, function(day) {
      number <- as.integer(as.Date(day))
      if (number %% 50 == 0) daily_day(day) else # a day without any value
        daily_day(day, movement.steps.value = 5000 + number %% 9000)
    })))
    normalize_batch(store$con, store$rules, ids[["batch_id"]])
  }
  # Records that are not usable.
  ingest(store, "activity_list", json_list(vapply(1:50, function(i) {
    json_object(activityId = 900000 + i, distance = quoted("wrong"))
  }, "")))
  for (operation in WINDOW_OPERATIONS) {
    db_execute(store$con, "
      WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1)
      INSERT INTO sync_coverage (source_id, operation, local_date, completed_at, completed_on,
                                 records, attempted_at, outcome)
      SELECT 1, ?2, date('2030-06-15', '-' || i || ' days'), '2030-06-15T00:00:00Z', '2030-06-15',
             0, '2030-06-15T00:00:00Z', 'complete' FROM n", DAYS, operation)
  }
  db_execute(store$con, "
    WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 8000)
    INSERT INTO sync_work (source_id, kind, operation, identity_key, workload, period_end, state,
                           created_at, updated_at)
    SELECT 1, 'detail', 'activity_detail', 'id:' || i, 'backfill',
           date('2030-06-15', '-' || (i % 3650) || ' days'), 'completed',
           '2030-06-15T00:00:00Z', '2030-06-15T00:00:00Z' FROM n")
}

# ---- Measuring ---------------------------------------------------------------------------------

seconds <- function(code) system.time(code, gcFirst = FALSE)[["elapsed"]]
# Milliseconds: the first call on a new connection, then after a warm-up.
latency <- function(path, call, times = 200) {
  now <- function() as.numeric(Sys.time()) * 1000
  timed <- function(con, i) {
    began <- now()
    call(con, i)
    now() - began
  }
  first <- vapply(1:20, function(i) with_database(path, function(con) timed(con, i)), 0)
  con <- open_database(path)
  on.exit(DBI::dbDisconnect(con))
  for (i in 1:20) call(con, i)
  warm <- vapply(seq_len(times), function(i) timed(con, i), 0)
  quantiles <- function(x) round(stats::quantile(x, c(0.5, 0.95), names = FALSE), 2)
  list(new_connection_p50_p95 = quantiles(first), warm_p50_p95 = quantiles(warm))
}

measure_reads <- function(path, count, rules) {
  pick <- function(i) 1L + (i * 7919L) %% count
  query <- function(sql, ...) {
    values <- list(...)
    function(con, i) do.call(db_query, c(list(con, sql), lapply(values, function(v) v(i))))
  }
  from <- function(i) format(LAST_DAY - (i * 17L) %% (DAYS - 90L) - 90L)
  to <- function(i) format(LAST_DAY - (i * 17L) %% (DAYS - 90L))
  id <- function(i) paste0("id:", pick(i))
  by_key <- "(SELECT observation_id FROM core_observations
              WHERE source_id = 1 AND domain = 'activity' AND identity_key = ?)"
  queries <- list(
    activities_of_90_days = query(
      "SELECT * FROM core_activities WHERE local_date BETWEEN ? AND ? ORDER BY local_date",
      from, to
    ),
    running_by_month_of_10_years = query(
      "SELECT substr(local_date, 1, 7) AS month, count(*) AS n, sum(distance_m) AS distance
       FROM core_activities WHERE activity_type = 'running' GROUP BY 1"
    ),
    one_activity = query(paste("SELECT * FROM core_activities WHERE observation_id =", by_key), id),
    samples_of_one_activity = query(
      paste("SELECT * FROM core_activity_samples WHERE observation_id =", by_key,
            "ORDER BY sample_sequence"), id
    ),
    laps_of_one_activity = query(
      paste("SELECT * FROM core_activity_laps WHERE observation_id =", by_key), id
    ),
    daily_health_of_90_days = query(
      "SELECT * FROM core_daily_health WHERE local_date BETWEEN ? AND ? ORDER BY local_date",
      from, to
    ),
    history_of_one_activity = query(
      paste("SELECT * FROM core_observation_versions WHERE observation_id =", by_key), id
    )
  )
  config <- list(settings = sync_settings(list(history_start = format(LAST_DAY - DAYS + 1))),
                 problem = NULL)
  functions <- list(
    sync_status = function(con, i) sync_status(con, config),
    backup_status = function(con, i) backup_status(con),
    integrity_status = function(con, i) integrity_status(con),
    blocks_of_one_recording = function(con, i) {
      revision <- db_query(con, "SELECT current_revision_id AS id FROM raw_records
        WHERE operation = 'original_file' AND identity_key = ?", id(i))$id
      read_blocks(con, revision)
    }
  )
  list(
    queries_ms = lapply(queries, function(call) latency(path, call)),
    functions_ms = lapply(functions, function(call) latency(path, call, 60))
  )
}

# What M4 will store, in a file of its own. Nothing of it is part of the application.
measure_future_shapes <- function() {
  path <- tempfile()
  con <- DBI::dbConnect(RSQLite::SQLite(), path)
  on.exit({
    DBI::dbDisconnect(con)
    unlink(path)
  })
  for (table in c("sets", "entries")) {
    DBI::dbExecute(con, sprintf("CREATE TABLE %s (id INTEGER PRIMARY KEY, day TEXT, kind INTEGER,
                                 a REAL, b REAL) STRICT", table))
    DBI::dbExecute(con, sprintf("
      WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 50000)
      INSERT INTO %s SELECT i, date('2030-06-15', '-' || (i %% 3650) || ' days'), i %% 60,
             i %% 12 + 1.0, i %% 150 + 0.5 FROM n", table))
    DBI::dbExecute(con, sprintf("CREATE INDEX %s_kind ON %s (kind, day)", table, table))
  }
  time <- vapply(1:200, function(i) {
    1000 * seconds(DBI::dbGetQuery(
      con, "SELECT day, max(a * b) FROM sets WHERE kind = ? GROUP BY day", params = list(i %% 60)
    ))
  }, 0)
  p95 <- stats::quantile(time, 0.95, names = FALSE)
  list(rows_each = 50000, history_of_one_exercise_p95_ms = p95)
}

# The SQLite of R cannot tell how large a table is. The program of the system can.
sizes <- function(path) {
  text <- system2("sqlite3", c("-readonly", shQuote(path), shQuote(
    "SELECT name, round(sum(pgsize) / 1048576.0, 1) FROM dbstat
     GROUP BY name ORDER BY 2 DESC LIMIT 8"
  )), stdout = TRUE, stderr = FALSE)
  parts <- strsplit(text, "|", fixed = TRUE)
  as.list(stats::setNames(as.numeric(vapply(parts, `[`, "", 2)), vapply(parts, `[`, "", 1)))
}

work <- function(folder, samples) {
  setwd("tests/testthat")
  suppressPackageStartupMessages(library(testthat))
  for (file in list.files(".", "^helper")) source(file)
  assign("log_event", function(...) invisible(), envir = globalenv())
  marker <- file.path(folder, "superset-benchmark")
  if (!file.exists(marker)) {
    there <- list.files(folder, all.files = TRUE, no.. = TRUE)
    if (length(there) > 0) stop("The folder is not empty")
    file.create(marker)
    dir.create(file.path(folder, "backups"))
  }
  config <- test_config(folder)
  initialize_database(config, migrations_dir)
  store <- list(
    con = open_database(config$db_path), path = config$db_path, config = config,
    rules = load_rules(definitions_dir),
    backup = list(dir = normalizePath(file.path(folder, "backups")),
                  recipients = unname(identities()$keys[1:2]), problem = NULL)
  )
  store$source_id <- ensure_source(store$con, "garmin")
  set_up_destination(store$con, config, store$backup, repo_root)
  fit <- fit_rules()
  if (count_rows(store, "core_daily_health") == 0) add_background(store)
  done <- count_rows(store, "core_activity_recordings")
  target <- samples %/% SAMPLES_EACH
  filling <- seconds(for (i in seq(done + 1, length.out = max(0, target - done))) {
    add_activity_data(store, fit, i)
  })
  # One activity that is deleted again, so that there are directives for a restoration.
  gone <- 800000L + target
  add_activity_data(store, fit, gone)
  deletion <- seconds(delete_now(store, deletion_items(paste0("activity id:", gone))))
  result <- list(
    samples = count_rows(store, "core_activity_samples"),
    activities = count_rows(store, "core_activities"),
    days = count_rows(store, "core_daily_health"),
    revisions = count_rows(store, "raw_record_revisions"),
    versions = count_rows(store, "core_observation_versions"),
    deletions = count_rows(store, "meta_deletions"),
    database_mib = round(database_bytes(store$con) / 2^20, 1),
    largest_parts_mib = sizes(store$path),
    filling = list(activities = target - done, seconds = filling,
                   ms_each = 1000 * filling / max(1, target - done)),
    deletion_with_cleaning_s = deletion
  )
  reads <- measure_reads(store$path, target, store$rules)
  result <- c(result, reads, list(future_shapes = measure_future_shapes()))
  result$quick_check_s <- seconds(stopifnot(check_structure(store$con, "quick")))
  Sys.sleep(1)
  about <- NULL
  result$backup_s <- seconds(about <- back_up(store))
  result$backup_mib <- round(about$bytes / 2^20, 1)
  state <- NULL
  result$complete_check_s <- seconds(
    state <- check_everything(store$con, store$rules, store$backup$dir)
  )
  stopifnot(state$state == "complete", sum(unlist(state$findings)) == 0)
  DBI::dbDisconnect(store$con)
  # Into the place of the active database, as after a loss. The identities differ in each stage, and
  # only the newest backup is needed.
  result$restoration_s <- seconds({
    plan <- restore_plan(store, about$name)
    activate_restore(config, store$backup, repo_root, plan$confirmation)
  })
  store$con <- open_database(config$db_path)
  stopifnot(count_rows(store, "core_activity_samples") == result$samples)
  DBI::dbDisconnect(store$con)
  unlink(leftover_copies(config$db_path))
  cat(jsonlite::toJSON(result, auto_unbox = TRUE, pretty = TRUE, digits = 2), "\n")
}

args <- commandArgs(trailingOnly = TRUE)
if (length(args) == 3 && args[1] == "work") {
  work(args[2], as.integer(args[3]))
} else if (length(args) == 2 && dir.exists(args[1]) && grepl("^[0-9]+$", args[2])) {
  stopifnot(as.numeric(args[2]) <= SAMPLES_EACH * ACTIVITIES_FULL)
  supervise(normalizePath(args[1]), as.numeric(args[2]))
} else {
  stop("Usage: Rscript tests/longitudinal_benchmark.R FOLDER SAMPLES")
}
