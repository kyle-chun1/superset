# The only way from a synchronization to the provider. request_gate() wraps the function that
# sends, so every physical attempt passes here: reads, pages, repetitions, files and tokens.
#
# An attempt is written to the database before it is sent and committed to the disk. If the
# process ends in between, it was counted and perhaps never sent. The opposite cannot happen.

# Wraps `send` for garmin_client(limit = ).
request_gate <- function(sync) {
  function(send) {
    force(send)
    function(request) {
      category <- request_category(request)
      request_id <- authorize_request(sync, category, request$operation, request)
      request$timeout <- min(request$timeout, sync$settings[[paste0(category, "_timeout")]])
      began <- sync$clock$uptime()
      response <- tryCatch(send(request), garmin_error = identity)
      record_answer(sync, request_id, request$operation, response, sync$clock$uptime() - began)
      if (inherits(response, "garmin_error")) stop(response)
      response
    }
  }
}

request_category <- function(request) {
  if (identical(request$path, GARMIN_TOKEN_PATH)) {
    "token"
  } else if (identical(request$operation, "activity_file")) {
    "file"
  } else {
    "json"
  }
}

# Ownership is checked by the guard of the connection, in the same transaction. Returns the
# number of the counted attempt, waits if the pace demands it, or stops.
authorize_request <- function(sync, category, operation, request = NULL) {
  repeat {
    decision <- ingest_transaction(sync$con, function() {
      now <- correct_clock(sync$con, sync$clock, sync$settings$lease_seconds)
      check_permission(sync, category)
      check_stage(sync, category, request)
      cooldown <- cooldown_left(sync, now)
      if (cooldown > sync$settings$longest_backoff) sync_stop("cooldown")
      if (time_left(sync) < seconds_needed(sync, category)) sync_stop("deadline")
      if (request_capacity(sync)[[category]] < 1) {
        sync_stop("budget", if (category == "file") "file")
      }
      wait <- max(cooldown, pace_left(sync, category, now))
      if (wait > 0) list(wait = wait) else list(id = count_request(sync, category, operation, now))
    })
    if (!is.null(decision$id)) {
      return(decision$id)
    }
    pause(sync, decision$wait)
  }
}

check_permission <- function(sync, category = "json") {
  check_not_cancelled(sync)
  halted <- db_query(sync$con, "SELECT halted_reason FROM sync_coordinator")$halted_reason
  if (!is.na(halted)) sync_stop(halted)
  # The stage that only exchanges the key has no item.
  if (category == "token" && is.null(sync$work) && identical(sync$stage$stage, "G1")) {
    return(invisible())
  }
  work <- db_query(
    sync$con, "SELECT w.*, p.state AS parent FROM sync_work w
               LEFT JOIN sync_work p ON p.work_id = w.depends_on WHERE w.work_id = ?",
    sync$work$work_id
  )
  if (nrow(work) != 1 || work$state != "running" || !work$parent %in% c(NA, "completed")) {
    sync_stop("work_not_ready")
  }
  if (is_suppressed_work(sync, work)) sync_stop("suppressed")
}

# A file also needs the time to decode it.
seconds_needed <- function(sync, category) {
  s <- sync$settings
  switch(category,
    json = s$json_timeout, token = s$token_timeout, file = s$file_timeout + s$decoder_timeout
  )
}

# How many attempts of each category the three limits still allow. An attempt leaves a window
# exactly 3,600 or 86,400 seconds after it was made.
request_capacity <- function(sync) {
  now <- sync$clock$now()
  used <- requests_used(sync$con, now, sync$run_id)
  s <- sync$settings
  left <- function(kind, rows) {
    max(0, min(
      s[[paste0("run_", kind)]] - sum(rows$run), s[[paste0("hour_", kind)]] - sum(rows$hour),
      s[[paste0("day_", kind)]] - sum(rows$day)
    ))
  }
  total <- left("requests", used)
  stage_capacity(sync, list(
    json = total,
    file = min(total, left("files", used[used$category == "file", ])),
    token = min(total, left("tokens", used[used$category == "token", ]))
  ))
}

requests_used <- function(con, now, run_id = NA_integer_) {
  db_query(
    con, "SELECT category, sum(run_id IS ?) AS run, sum(counted_at > ?) AS hour,
                 sum(counted_at > ?) AS day
          FROM sync_requests WHERE counted_at > ? OR run_id IS ? GROUP BY category",
    run_id, now - 3600, now - 86400, now - 86400, run_id
  )
}

# Between two attempts of different categories the longer of their intervals counts, so changing
# the category never helps. The last attempt can belong to an earlier execution.
pace_left <- function(sync, category, now) {
  last <- db_query(
    sync$con, "SELECT category, counted_at FROM sync_requests
               ORDER BY counted_at DESC, request_id DESC LIMIT 1"
  )
  if (nrow(last) == 0) {
    return(0)
  }
  interval <- max(unlist(sync$settings[paste0(c(category, last$category), "_interval")]))
  max(0, last$counted_at + interval - now)
}

count_request <- function(sync, category, operation, now) {
  db_query(
    sync$con, "INSERT INTO sync_requests
                 (run_id, work_id, category, operation, workload, dispatched_at, counted_at)
               VALUES (?, ?, ?, ?, ?, ?, ?) RETURNING request_id",
    sync$run_id, c(sync$work$work_id, NA_integer_)[1], category, operation,
    c(sync$work$workload, "incremental")[1], utc_text(now), now
  )$request_id
}

# ---- Answers -------------------------------------------------------------------------

record_answer <- function(sync, request_id, operation, response, seconds) {
  save <- function(con) save_answer(sync, con, request_id, operation, response, seconds)
  tryCatch(save(sync$con), sync_stop = function(e) {
    # The computer slept for longer than the lease, so nothing may be saved as data any more. But
    # a pause that the provider asks for makes every later owner more careful, and must not be
    # lost.
    unguarded <- sync$con
    attr(unguarded, "write_guard") <- NULL
    save(unguarded)
    stop(e)
  })
}

save_answer <- function(sync, con, request_id, operation, response, seconds) {
  status <- as.integer(c(response$status, NA)[1])
  ingest_transaction(con, function() {
    # The clock can have been changed while the request was on its way. A pause must not begin at
    # a time that is corrected once more later.
    now <- correct_clock(con, sync$clock, sync$settings$lease_seconds)
    problem <- if (inherits(response, "garmin_error")) {
      response
    } else if (!response$status %in% c(200L, 204L)) {
      garmin_status_error(response, operation, as.POSIXct(now, origin = "1970-01-01"))
    }
    bytes <- if (is.null(problem)) c(response$size, length(response$body))[1] else NA_real_
    db_execute(
      con, "UPDATE sync_requests SET outcome = ?, http_status = ?, seconds = ?, bytes = ?
                 WHERE request_id = ?",
      if (is.null(problem)) "ok" else problem$category, status, seconds, as.integer(bytes),
      request_id
    )
    if (!is.null(problem)) start_cooldown(sync, problem, now, con)
  })
}

# A provider that asks for time gets it, for every kind of request and across executions. A
# cooldown never becomes shorter. Without a usable time, a rate limit means 15 minutes.
start_cooldown <- function(sync, problem, now, con = sync$con) {
  asked <- problem$retry_after_seconds
  usable <- !is.na(asked) && asked > 0
  if (!usable && problem$category != "rate_limited") {
    return(invisible())
  }
  # Nobody asks for more than a month on purpose.
  seconds <- if (usable) min(asked, 30 * 86400) else sync$settings$rate_limit_cooldown
  db_execute(
    con, "UPDATE sync_coordinator SET cooldown_set_at = ?, cooldown_until = ?,
                 cooldown_reason = ? WHERE cooldown_until IS NULL OR cooldown_until < ?",
    now, now + seconds, problem$category, now + seconds
  )
}

cooldown_left <- function(sync, now) {
  until <- db_query(sync$con, "SELECT cooldown_until FROM sync_coordinator")$cooldown_until
  if (is.na(until)) 0 else max(0, until - now)
}

# ---- One read ------------------------------------------------------------------------

# Do `call(client)` with a bounded number of attempts. This is the only place where a
# synchronization repeats a request: the client sends each one once. A refused token is renewed
# once, and the repetition counts as one of the attempts.
call_provider <- function(sync, category, call) {
  allowed <- sync$settings[[paste0(category, "_attempts")]]
  for (attempt in seq_len(allowed)) {
    result <- tryCatch(
      {
        # Creating the client fails if the integration is off or not set up.
        if (is.null(sync$client)) sync$client <- sync$open_client(request_gate(sync), sync$clock)
        call(sync$client)
      },
      garmin_error = identity
    )
    if (!inherits(result, "garmin_error")) {
      sync$token_refused <- FALSE
      sync$failures <- 0L
      return(result)
    }
    if (result$category %in% GARMIN_LOCAL) sync_stop(result$category)
    if (identical(result$operation, "token_exchange")) token_failed(sync, result)
    if (result$category == "authentication_failed") {
      # Garmin refused a brand new token as well.
      if (isTRUE(sync$token_refused)) {
        sync$client$refuse_key()
        halt(sync)
      }
      sync$client$renew_token()
      sync$token_refused <- TRUE
    } else if (!result$retryable || identical(result$status, 500L)) {
      break
    } else if (attempt < allowed && result$category != "rate_limited") {
      # After a rate limit, the cooldown decides how long to wait.
      pause(sync, backoff(sync, attempt))
    }
  }
  if (is_temporary(result)) sync$failures <- sync$failures + 1L
  stop(result)
}

# Problems of this installation. No request was sent, and no item is to blame.
GARMIN_LOCAL <- c(
  "integration_disabled", "configuration_invalid", "credential_missing", "credential_invalid"
)

is_temporary <- function(problem) {
  problem$retryable || problem$category == "authentication_failed"
}

# A token exchange is never repeated by itself. If it was refused, only the owner can help.
token_failed <- function(sync, problem) {
  if (problem$retryable) sync_stop("provider_unavailable")
  halt(sync)
}

halt <- function(sync) {
  ingest_transaction(sync$con, function() {
    db_execute(sync$con, "UPDATE sync_coordinator SET halted_reason = 'authentication_failed'")
  })
  sync_stop("authentication_failed")
}

# 2, 4, 8 seconds and so on, plus up to half as much again by chance, never above the ceiling.
backoff <- function(sync, attempt) {
  base <- sync$settings$first_backoff * 2^(attempt - 1)
  min(base * (1 + 0.5 * sync$clock$random()), sync$settings$longest_backoff)
}
