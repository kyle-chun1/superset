# One execution, the same for a person and for a later scheduler.

SYNC_WORKLOADS <- list(
  full = c("incremental", "reconciliation", "backfill"), incremental = "incremental",
  backfill = "backfill", reconciliation = "reconciliation", local = character()
)
# What the owner can name, and the operations it stands for.
SYNC_DOMAINS <- list(
  activities = c("activity_list", "activity_detail"), recordings = "original_file",
  daily = "daily_summary", sleep = "sleep_daily", hrv = "hrv_daily", body = "weight"
)

# Only the owner leaves a kind of data out, in the settings. A provider that refuses one does not.
enabled_domains <- function(settings) setdiff(names(SYNC_DOMAINS), settings$excluded_domains)
enabled_operations <- function(settings) {
  as.character(unlist(SYNC_DOMAINS[enabled_domains(settings)], use.names = FALSE))
}

# `request` is list(mode, domains, activities, retry). Mode "local" contacts nobody. With
# `activities`, identifiers as text, only those are read. `open_client(limit, clock)` creates
# the client and is not called before the first request is due. `request$stage` names a stage of the
# first live use, which then decides alone what is read. `use` is list(config, backup, source_root),
# for what has to agree outside of the database. The rest is for tests.
# Returns list(state, reason, run_id).
synchronize <- function(path, definitions_dir, settings, request, open_client,
                        clock = sync_clock(), decode = run_decoder,
                        check_decoder = decoder_usable, base = dirname(tempdir()),
                        source_root = "..", use = NULL) {
  if (identical(request$stage, "G1")) {
    return(authenticate_stage(
      path, settings, request, open_client, clock, base, source_root, use
    ))
  }
  rules <- load_rules(definitions_dir)
  recording_rules <- load_recording_rules(definitions_dir)
  with_coordinator(path, settings, request$mode, function(sync) {
    sync$rules <- rules
    sync$recording_rules <- recording_rules
    sync$open_client <- open_client
    sync$decode <- decode
    sync$check_decoder <- check_decoder
    enabled <- enabled_domains(settings)
    domains <- if (is.null(request$domains)) enabled else intersect(request$domains, enabled)
    sync$operations <- if (is.null(sync$stage)) {
      as.character(unlist(SYNC_DOMAINS[domains], use.names = FALSE))
    } else {
      sync$stage$operations
    }
    sync$workloads <- SYNC_WORKLOADS[[request$mode]]
    # A recording that contradicts its activity leads to another look at both, which belongs to the
    # stage: otherwise it would wait forever.
    if (!is.null(sync$stage)) sync$workloads <- union(sync$workloads, "reconciliation")
    if (!is.null(request$domains)) {
      ingest_transaction(sync$con, function() {
        db_execute(sync$con, "UPDATE sync_runs SET selection = 1 WHERE run_id = ?", sync$run_id)
      })
    }
    sync$today <- local_day(clock)
    # The last item of the executions before this one.
    sync$left_over <- db_query(sync$con, "SELECT coalesce(max(work_id), 0) AS id FROM sync_work")$id

    if (isTRUE(request$retry)) retry_failed(sync)
    if (request$mode == "local") {
      revalidate_stored(sync)
    } else if (!is.null(request$activities)) {
      plan_targets(sync, request$activities)
    } else {
      plan_execution(sync)
    }
    work_through(sync)
  }, clock, base, source_root, request$stage, use)
}

# Until nothing is left that can be done now. Everything that has to stop the execution is a
# sync_stop from somewhere below.
work_through <- function(sync) {
  repeat {
    check_not_cancelled(sync)
    note_memory(sync)
    if (time_left(sync) <= 0) sync_stop("deadline")
    work <- next_local(sync)
    if (is.null(work) && length(sync$workloads) > 0) {
      if (is.null(sync$targets)) plan_next(sync)
      work <- next_provider(sync)
    }
    if (is.null(work)) break
    do_work(sync, work)
  }
  sync$note <- what_is_missing(sync)
  sync$up_to_date <- length(not_up_to_date(
    sync, intersect(WINDOW_OPERATIONS, enabled_operations(sync$settings))
  )) == 0
}

# Nothing is left that can be done now. That is not all right if the provider does not allow a
# kind of data, if the latest days were not read, for example because they wait after a failure, or
# if files wait for a decoder that is not installed. Returns the reason, or NULL.
what_is_missing <- function(sync) {
  if (length(sync$workloads) == 0) {
    return(NULL)
  }
  windows <- if (is.null(sync$targets)) intersect(WINDOW_OPERATIONS, sync$operations)
  wanted <- c(windows, setdiff(sync$operations, WINDOW_OPERATIONS))
  if (any(wanted %in% blocked_operations(sync$con))) {
    "provider_refused"
  } else if ("incremental" %in% sync$workloads && length(not_up_to_date(sync, windows)) > 0) {
    "recent_days_unread"
  } else if (isFALSE(sync$decoder) && RECORDING_OPERATION %in% sync$operations &&
               RECORDING_OPERATION %in% waiting_operations(sync)) {
    "decoder_missing"
  } else {
    switch(stage_gaps(sync), open = "stage_days_unread", refused = "provider_refused")
  }
}

# Which of these kinds have a day among the latest that this execution itself has not read? The
# database only knows when a day was read, and a clock that is changed would make that wrong.
not_up_to_date <- function(sync, operations) {
  Filter(function(operation) {
    latest <- days_between(lookback_start(sync, operation), sync$today)
    !all(latest %in% sync$days_read[[operation]])
  }, operations)
}

# Single activities that the owner has listed. Every safeguard applies to them too.
plan_targets <- function(sync, ids) {
  ingest_transaction(sync$con, function() {
    # Never NULL, which would mean that there is no selection.
    sync$targets <- as.integer(unlist(lapply(paste0("id:", ids), function(key) {
      detail <- if ("activity_detail" %in% sync$operations) {
        add_activity(sync, "activity_detail", key, "incremental", sync$today, reopen = TRUE)
      }
      recording <- if (RECORDING_OPERATION %in% sync$operations) {
        add_activity(
          sync, RECORDING_OPERATION, key, "incremental", sync$today,
          depends_on = c(detail, NA_integer_)[1], reopen = TRUE
        )
      }
      c(detail, recording)
    })))
  })
  sync$workloads <- unlist(SYNC_WORKLOADS$full)
}

# Check and interpret everything stored again with the present rules, without the provider. It
# can stop at any time: what has already been done is found unchanged or is skipped.
revalidate_stored <- function(sync) {
  con <- sync$con
  entities <- db_query(con, "
    SELECT DISTINCT source_id, domain, identity_key FROM raw_records
    WHERE source_id = ? AND operation <> 'original_file' ORDER BY 1, 2, 3", sync$source_id)
  recordings <- recordings_of(sync, unchecked = TRUE)
  in_steps <- function(rows, step) {
    for (row in seq_len(nrow(rows))) {
      if (time_left(sync) <= 0) sync_stop("deadline")
      results <- step(rows[row, ])
      ingest_transaction(con, function() settle_interpretations(sync, results))
    }
  }
  # The owner asked for it, so new time zone tables count too.
  rules <- sync$rules
  rules$all_again <- TRUE
  in_steps(entities, function(entity) normalize_entities(con, rules, entity))
  in_steps(recordings, function(entity) {
    found <- normalize_recording_entities(con, sync$recording_rules, entity)
    found$domain <- RECORDING_OPERATION
    found
  })
}
