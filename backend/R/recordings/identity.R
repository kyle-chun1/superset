# Does a recording belong to the activity it was requested for? Garmin's identifier says so, and
# what the file and the activity state independently must not contradict it. Pure functions,
# except for the two at the end. Missing evidence and contradicting evidence are never the same.

RECORDING_IDENTITY <- "1"
# With these the samples may be used.
IDENTITY_ACCEPTED <- c("verified", "partially_verified")

load_identity_rules <- function(definitions_dir, version = RECORDING_IDENTITY) {
  path <- file.path(definitions_dir, "recording-identity", version, "garmin.json")
  rules <- read_definition(path)
  rules$version <- version
  rules$sha256 <- paste0(openssl::sha256(readBin(path, "raw", file.size(path))))
  rules
}

# What the blocks of a file say about when, how long and what. Only approved fields are there:
# the sport of the whole session is not one of them.
recording_evidence <- function(blocks) {
  starts <- blocks$laps$fields$start_time$values
  elapsed <- decode_fit(list(
    values = blocks$laps$fields$total_elapsed_time$values,
    about = blocks$laps$spec$fields$total_elapsed_time
  ))
  samples <- blocks$samples$fields$timestamp$values
  samples <- samples[!is.na(samples)]
  # If the first lap does not say when it began, the others began later than the recording.
  basis <- if (isTRUE(!is.na(starts[1]))) "lap" else if (length(samples) > 0) "sample"
  start <- if (!is.null(basis)) min(if (basis == "lap") starts else samples, na.rm = TRUE)
  list(
    # A clock that counts from when the device was switched on says nothing about the date.
    start = if (!is.null(start) && start >= FIT_ABSOLUTE_TIME) start + FIT_EPOCH,
    basis = basis, device_clock = !is.null(start) && start < FIT_ABSOLUTE_TIME,
    # From the first start to the last end, so with pauses. Every lap must state both.
    elapsed = if (length(starts) > 0 && length(elapsed) == length(starts) &&
                    !anyNA(c(starts, elapsed))) {
      max(starts + elapsed) - min(starts)
    },
    sports = unique(stats::na.omit(blocks$samples$fields$activity_type$values))
  )
}

# `activity` has start_utc, elapsed_duration_s and source_type_key, each possibly NA. Returns the
# outcome and the evidence: results and differences, and no time or duration itself.
check_identity <- function(evidence, activity, rules) {
  found <- list(
    start = compare_start(evidence, activity$start_utc, rules$start),
    elapsed = compare_elapsed(evidence$elapsed, activity$elapsed_duration_s, rules$elapsed),
    sport = compare_sport(evidence$sports, activity$source_type_key, rules$sport)
  )
  results <- vapply(found, `[[`, "", "result")
  passed <- results[c("start", "elapsed")] == "pass"
  outcome <- if (results[["sport"]] == "unsupported") {
    "unsupported"
  } else if ("conflict" %in% results) {
    "conflict"
  } else if ("review" %in% results || !any(passed)) {
    # Without a single time that agrees, the identifier stands alone.
    "review_required"
  } else if (all(passed) && results[["sport"]] %in% c("equivalent", "hierarchical")) {
    "verified"
  } else {
    "partially_verified"
  }
  list(outcome = outcome, evidence = found)
}

compare_start <- function(evidence, start_utc, limits) {
  if (is.null(evidence$start) || is.na(start_utc)) {
    reason <- if (evidence$device_clock) {
      "device_clock"
    } else if (is.null(evidence$start)) {
      "not_in_file"
    } else {
      "not_in_activity"
    }
    return(list(result = "unverifiable", reason = reason))
  }
  stated <- as_seconds(sub("Z$", "", start_utc))
  difference <- evidence$start - stated
  list(
    result = within_limits(difference, limits$pass_s, limits$review_s),
    difference_s = difference, basis = evidence$basis
  )
}

# Elapsed time against elapsed time only. The time in motion and the time of the timer are other
# quantities and prove nothing here.
compare_elapsed <- function(recorded, stated, limits) {
  if (is.null(recorded) || is.na(stated)) {
    reason <- if (is.null(recorded)) "not_in_file" else "not_in_activity"
    return(list(result = "unverifiable", reason = reason))
  }
  # A share is a share of what the activity states.
  allowed <- function(kind) {
    max(limits[[paste0(kind, "_s")]], limits[[paste0(kind, "_share")]] * stated)
  }
  difference <- round(recorded - stated, 3)
  list(
    result = within_limits(difference, allowed("pass"), allowed("review")),
    difference_s = difference
  )
}

# A difference that is exactly the limit is still within it. Both are compared in milliseconds,
# so that 1 % of 3,600 is 36 and not a little more.
within_limits <- function(difference, pass, review) {
  size <- round(abs(difference) * 1000)
  if (size <= round(pass * 1000)) {
    "pass"
  } else if (size <= round(review * 1000)) {
    "review"
  } else {
    "conflict"
  }
}

compare_sport <- function(codes, type_key, rules) {
  sports <- unlist(rules$codes)[sprintf("%.0f", codes)]
  if (any(sports %in% unlist(rules$unsupported))) {
    return(list(result = "unsupported", reason = "several_sports"))
  }
  known <- if (!is.na(type_key)) rules$types[[type_key]]
  for (result in c("conflict", "equivalent", "hierarchical")) {
    if (any(sports %in% unlist(known[[result]]))) {
      return(list(result = result))
    }
  }
  reason <- if (length(codes) == 0) {
    "not_in_file"
  } else if (is.null(known)) {
    "activity_type_unknown"
  } else {
    "sport_unknown"
  }
  list(result = "unverifiable", reason = reason)
}

# ---- Storage ---------------------------------------------------------------------------

# The result for one file and the present version of its activity, saved once for each version
# of the rules. Call inside a transaction.
save_identity_check <- function(con, rules, revision_id, activity, evidence) {
  other <- db_query(
    con, "SELECT 1 FROM core_recording_checks WHERE rules = ? AND rules_sha256 <> ? LIMIT 1",
    rules$version, rules$sha256
  )
  if (nrow(other) > 0) ingest_abort("definition_changed")
  check <- check_identity(evidence, activity, rules)
  db_execute(
    con, "INSERT INTO core_recording_checks
            (raw_revision_id, observation_version_id, rules, rules_sha256, outcome, evidence,
             checked_at)
          SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7 WHERE NOT EXISTS (
            SELECT 1 FROM core_recording_checks
            WHERE raw_revision_id = ?1 AND observation_version_id = ?2 AND rules = ?3)",
    revision_id, activity$version_id, rules$version, rules$sha256, check$outcome,
    canonical_json(check$evidence), utc_now()
  )
  check$outcome
}
