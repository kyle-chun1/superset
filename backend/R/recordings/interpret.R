# From stored blocks to samples and laps in canonical units. Pure functions: the same blocks
# and dictionary always give the same result. Nothing is filled in, smoothed or reordered.

# Behavior that is written in R. Changes together with it.
RECORDING_NORMALIZATION <- "fit-normalization/1"

# FIT counts seconds from 1989-12-31 00:00:00 UTC. Numbers below the second constant count
# from when the device was switched on.
FIT_EPOCH <- 631065600
FIT_ABSOLUTE_TIME <- 268435456

# How a dictionary entry may use a field. The first is the ordinary case.
FIT_CONVERSIONS <- c("fit_scale", "fit_fraction", "fit_time", "fit_code")

load_fit_dictionary <- function(definitions_dir, version) {
  domains <- read_definition(
    file.path(definitions_dir, "dictionary", version, "recordings.json")
  )$domains
  for (metric in unlist(lapply(domains, `[[`, "metrics"), recursive = FALSE)) {
    check_metric(metric, FIT_CONVERSIONS)
  }
  names(domains) <- vapply(domains, `[[`, "", "domain")
  list(version = version, domains = domains)
}

# Returns the recording's time base, its samples and laps as columns, and issues, or a problem.
interpret_recording <- function(blocks, dictionary) {
  base <- time_base(blocks)
  if (!is.null(base$problem)) {
    return(base)
  }
  found <- list(
    samples = interpret_block(blocks, "samples", dictionary, base$seconds),
    laps = interpret_block(blocks, "laps", dictionary, base$seconds)
  )
  list(
    time_base_utc = if (base$absolute) fit_utc(base$seconds) else NA_character_,
    time_resolution_ms = if (is.na(base$seconds)) NA_integer_ else 1000L,
    samples = found$samples$columns, laps = found$laps$columns,
    issues = unique(rbind(
      block_issues(blocks), found$samples$issues, found$laps$issues,
      if (!is.na(base$seconds) && !base$absolute) issue("samples.timestamp", "device_time")
    ))
  )
}

# The earliest time of a sample or the start of a lap. It is only a reference point. An
# earlier timer event stays in its block with its own time.
time_base <- function(blocks) {
  times <- c(blocks$samples$fields$timestamp$values, blocks$laps$fields$start_time$values)
  others <- c(blocks$timer_events$fields$timestamp$values, blocks$laps$fields$timestamp$values)
  absolute <- c(times, others)[!is.na(c(times, others))] >= FIT_ABSOLUTE_TIME
  if (any(absolute) && !all(absolute)) {
    return(list(problem = "mixed_clocks"))
  }
  times <- times[!is.na(times)]
  list(
    seconds = if (length(times) > 0) min(times) else NA_real_,
    absolute = any(absolute) && length(times) > 0
  )
}

fit_utc <- function(seconds) {
  time <- as.POSIXct(seconds + FIT_EPOCH, origin = "1970-01-01", tz = "UTC")
  format(time, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
}

interpret_block <- function(blocks, kind, dictionary, base) {
  block <- blocks[[kind]]
  columns <- list()
  issues <- no_issues()
  for (metric in usable_metrics(dictionary, paste0("activity_", kind))) {
    found <- interpret_metric(metric, block, base)
    columns[[sub("^.*[.]", "", metric$column)]] <- found$values
    if (length(found$codes) > 0) {
      issues <- rbind(issues, issue(metric$sources[[1]]$path, found$codes))
    }
  }
  list(columns = columns, issues = issues)
}

interpret_metric <- function(metric, block, base) {
  uses <- vapply(metric$sources, `[[`, "", "conversion")
  given <- lapply(metric$sources, function(source) {
    name <- sub("^[a-z_]+[.]", "", source$path)
    values <- block$fields[[name]]$values
    if (is.null(values)) values <- rep(NA_real_, block$rows)
    list(values = values, about = block$spec$fields[[name]])
  })
  first <- given[[1]]
  codes <- character()
  values <- switch(uses[1],
    fit_time = (first$values - base) * 1000,
    fit_code = {
      named <- unname(unlist(metric$codes)[sprintf("%.0f", first$values)])
      if (any(is.na(named) & !is.na(first$values))) codes <- "unknown_code"
      named
    },
    decode_fit(first)
  )
  if ("fit_fraction" %in% uses) {
    # Adding is exact here: the fraction counts in steps of 1/128.
    part <- decode_fit(given[[which(uses == "fit_fraction")]])
    part[is.na(part)] <- 0
    values <- values + part
  } else if (length(given) == 2) {
    # Two forms of one quantity with one scale (owner decision OD-06). No form is preferred.
    other <- decode_fit(given[[2]])
    differ <- !is.na(values) & !is.na(other) & values != other
    values <- ifelse(is.na(values), other, values)
    values[differ] <- NA
    if (any(differ)) codes <- "source_disagreement"
  }
  for (rule in unlist(metric$validation)) {
    refused <- !is.na(values) & !VALIDATION_RULES[[rule]](values)
    values[refused] <- NA
    if (any(refused)) codes <- c(codes, rule)
  }
  list(values = values, codes = codes)
}

# The documented value / scale - offset, applied once and without a second rounding.
decode_fit <- function(field) {
  scale <- field$about$scale
  if (is.null(scale)) scale <- 1
  (field$values - sum(field$about$offset) * scale) / scale
}

# Fields that were there but could not be kept.
block_issues <- function(blocks) {
  issues <- no_issues()
  for (kind in names(blocks)) {
    for (name in names(blocks[[kind]]$fields)) {
      codes <- intersect(c("unreadable", "wrong_type"), names(blocks[[kind]]$fields[[name]]))
      if (length(codes) > 0) issues <- rbind(issues, issue(paste0(kind, ".", name), codes))
    }
  }
  issues
}

# ---- Samples in laps ------------------------------------------------------------------

LAP_RESOLUTION_MS <- 1000

# Which lap does each sample lie in? Calculated when needed and never stored.
#
# `lap` is what the recording shows: the only lap with start <= time < start + elapsed.
# Starts are whole seconds and elapsed times are not, so neighbours can share up to a second
# or leave a gap. There `lap` stays empty, and `inferred_lap` follows a convention: the lap
# that starts last, or in a gap the one that has just ended. `basis` says which case it is:
#   exact     inside one lap
#   rounding  inside several that share no more than a second
#   ambiguous inside several that share more. Nothing is inferred, however near an edge is
#   adjacent  inside none, but within a second of a start or end
#   outside, no_time
sample_laps <- function(offset_ms, start_ms, elapsed_s) {
  end_ms <- start_ms + elapsed_s * 1000
  usable <- which(!is.na(end_ms))
  place <- function(time) {
    if (is.na(time)) {
      return(list("no_time", NA, NA, FALSE))
    }
    near <- function(edge) abs(time - edge) <= LAP_RESOLUTION_MS
    at_edge <- any(near(start_ms[usable]) | near(end_ms[usable]))
    inside <- usable[start_ms[usable] <= time & time < end_ms[usable]]
    if (length(inside) == 1) {
      return(list("exact", inside, inside, at_edge))
    }
    if (length(inside) > 1) {
      if (share_more_than_rounding(start_ms[inside], end_ms[inside])) {
        return(list("ambiguous", NA, NA, at_edge))
      }
      return(list("rounding", NA, only_largest(inside, start_ms), at_edge))
    }
    ended <- usable[end_ms[usable] <= time & near(end_ms[usable])]
    if (share_more_than_rounding(start_ms[ended], end_ms[ended])) ended <- integer()
    list(if (at_edge) "adjacent" else "outside", NA, only_largest(ended, end_ms), at_edge)
  }
  placed <- lapply(offset_ms, place)
  data.frame(
    lap = vapply(placed, function(p) as.integer(p[[2]]), 0L),
    inferred_lap = vapply(placed, function(p) as.integer(p[[3]]), 0L),
    basis = vapply(placed, `[[`, "", 1),
    near_edge = vapply(placed, `[[`, TRUE, 4)
  )
}

share_more_than_rounding <- function(start_ms, end_ms) {
  shared <- outer(end_ms, end_ms, pmin) - outer(start_ms, start_ms, pmax)
  any(shared[upper.tri(shared)] > LAP_RESOLUTION_MS)
}

# The lap with the largest value, if there is only one.
only_largest <- function(laps, values) {
  best <- laps[values[laps] == max(values[laps], -Inf)]
  if (length(best) == 1) best else NA_integer_
}
