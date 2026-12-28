# The implemented part of Garmin's Personal API. Everything here comes from
# Garmin's OpenAPI document 1.0.0, read on 2026-12-26. docs/integrations/garmin.md
# has the full inventory and says what is documented, inferred or unknown.
#
# `fields` are the ones checked in every record. Their absence is normal and is
# never an error, except for `required`. A field that is present with the wrong
# type makes the record invalid. Unlisted fields pass through unchecked.

GARMIN_OPERATIONS <- list(
  activity_list = list(
    path = "/activitylist-service/activities/search/activities",
    schema = "SummarizedActivityDTO",
    id = "activityId", utc = "startTimeGMT", local = "startTimeLocal",
    required = c("activityId", "startTimeLocal"),
    fields = c(
      activityId = "id", startTimeGMT = "time", startTimeLocal = "time",
      activityType = "object", distance = "measure", duration = "measure",
      movingDuration = "measure", elapsedDuration = "measure", elevationGain = "measure",
      averageSpeed = "measure", averageHR = "measure", maxHR = "measure",
      averageRunningCadenceInStepsPerMinute = "measure", calories = "measure",
      vO2MaxValue = "measure", lapCount = "measure"
    )
  ),
  activity_detail = list(
    path = "/activity-service/activity/%s",
    schema = "ActivitySummaryDTO",
    id = "activityId", utc = "summaryDTO.startTimeGMT", local = "summaryDTO.startTimeLocal",
    required = c("activityId", "summaryDTO"),
    fields = c(
      activityId = "id", summaryDTO = "object", activityTypeDTO = "object",
      timeZoneUnitDTO = "object", metadataDTO = "object",
      summaryDTO.startTimeGMT = "time", summaryDTO.startTimeLocal = "time",
      summaryDTO.distance = "measure", summaryDTO.duration = "measure",
      summaryDTO.movingDuration = "measure", summaryDTO.elapsedDuration = "measure",
      summaryDTO.elevationGain = "measure", summaryDTO.averageSpeed = "measure",
      summaryDTO.averageHR = "measure", summaryDTO.maxHR = "measure",
      summaryDTO.averageRunCadence = "measure", summaryDTO.calories = "measure"
    )
  ),
  # Garmin types the sleep times as date-time but describes them as milliseconds.
  # They are not interpreted until a real response settles it.
  sleep_daily = list(
    path = "/sleep-service/sleep/dailySleepSummariesByDate",
    schema = "DailySleepDTO",
    dates = "query", max_days = 31L, items = NULL,
    id = "id", local = "calendarDate",
    required = "calendarDate",
    fields = c(
      id = "id", calendarDate = "date", sleepTimeSeconds = "measure",
      napTimeSeconds = "measure", deepSleepSeconds = "measure", lightSleepSeconds = "measure",
      remSleepSeconds = "measure", awakeSleepSeconds = "measure",
      unmeasurableSleepSeconds = "measure", avgHeartRate = "measure", sleepScores = "object"
    )
  ),
  # Garmin documents no limit here. 28 days is this application's own, equal to
  # the shortest limit Garmin documents for any daily endpoint.
  hrv_daily = list(
    path = "/hrv-service/hrv/daily/%s/%s",
    schema = "HrvSummaryDTO",
    dates = "path", max_days = 28L, items = "hrvSummaries",
    local = "calendarDate",
    required = "calendarDate",
    fields = c(
      calendarDate = "date", weeklyAvg = "measure", lastNightAvg = "measure",
      lastNight5MinHigh = "measure", baseline = "object", status = "text"
    )
  ),
  # Garmin documents "1 year". 365 days is valid whether or not that means a leap
  # year.
  daily_summary = list(
    path = "/usersummary-service/v2/dailysummaries",
    schema = "UserDailySummaryV2DTO",
    dates = "query", max_days = 365L, items = "data",
    id = "uuid", local = "calendarDate",
    required = "calendarDate",
    fields = c(
      uuid = "text", calendarDate = "date", source = "text",
      heartRate = "object", heartRate.restingValue = "measure",
      heartRate.minValue = "measure", heartRate.maxValue = "measure",
      movement = "object", movement.steps = "object", movement.steps.value = "measure",
      movement.steps.distanceInMeters = "measure",
      calories = "object", calories.burnedTotal = "measure",
      calories.burnedActive = "measure", calories.burnedResting = "measure",
      intensityMinutes = "object", intensityMinutes.moderate = "measure",
      intensityMinutes.vigorous = "measure",
      stress = "object", stress.avgLevel = "measure"
    )
  ),
  weight = list(
    path = "/weight-service/weight/all/%s/%s",
    schema = "DateWeightDTO",
    dates = "path", max_days = 364L, items = NULL,
    epoch = "timestampGMT", local = "calendarDate",
    required = "calendarDate",
    fields = c(
      calendarDate = "date", timestampGMT = "measure", weight = "measure", bmi = "measure",
      bodyFat = "measure", bodyWater = "measure", boneMass = "measure", muscleMass = "measure"
    )
  )
)

# Reads that did not finish still return what arrived. `complete` says whether
# everything in the range was read, and `stop_reason` says why reading ended.
garmin_result <- function(operation, records, complete = TRUE, stop_reason = "finished",
                          pages = 1L, duplicates = 0L, error = NULL) {
  list(
    operation = operation, records = records, complete = complete,
    stop_reason = stop_reason, pages = pages, duplicates = duplicates,
    invalid = sum(vapply(records, function(r) r$validation_status == "invalid", logical(1))),
    error = error
  )
}

# ---- Activities ---------------------------------------------------------------

# Activities whose local start date is from `start` to `end`, both included.
#
# Garmin pages by offset and does not document a maximum page size. A server may
# return fewer records than asked for, so a short page does not prove the end.
# Only an empty page does, which costs one more request.
garmin_list_activities <- function(client, start, end, page_size = 20L, max_pages = 10L,
                                   max_records = 500L) {
  operation <- "activity_list"
  range <- garmin_date_range(operation, start, end)
  page_size <- garmin_count(operation, page_size, 99L)
  max_pages <- garmin_count(operation, max_pages, 100L)
  max_records <- garmin_count(operation, max_records, 5000L)

  records <- list()
  seen <- character()
  offset <- 0
  duplicates <- 0L
  finish <- function(complete, reason, pages, error = NULL) {
    garmin_result(operation, records, complete, reason, pages, duplicates, error)
  }

  for (page in seq_len(max_pages)) {
    body <- tryCatch(
      do.call(client$get, garmin_range_request(operation, range, offset, page_size)),
      garmin_error = identity
    )
    if (inherits(body, "garmin_error")) {
      # With nothing read yet there is no partial result to protect.
      if (page == 1L) stop(body)
      return(finish(FALSE, "interrupted", page - 1L, body))
    }
    items <- garmin_items(operation, body)
    if (length(items) == 0) {
      return(finish(TRUE, "finished", page))
    }
    if (length(items) > page_size) {
      garmin_abort("invalid_response", operation, detail = "A page is larger than requested.")
    }

    found <- lapply(items, garmin_record, operation = operation, client = client, range = range)
    ids <- vapply(found, function(r) r$source_record_id, character(1))
    repeated <- !is.na(ids) & (ids %in% seen | duplicated(ids))
    duplicates <- duplicates + sum(repeated)
    records <- c(records, found[!repeated])
    seen <- c(seen, ids[!repeated])
    if (all(repeated)) {
      return(finish(FALSE, "no_progress", page))
    }
    if (length(records) >= max_records) {
      records <- records[seq_len(max_records)]
      return(finish(FALSE, "record_limit", page))
    }
    offset <- offset + length(items)
  }
  finish(FALSE, "page_limit", max_pages)
}

# Operation, path and query of one read of a range of dates. Only activities have pages.
garmin_range_request <- function(operation, range, offset = 0, page_size = NULL) {
  spec <- GARMIN_OPERATIONS[[operation]]
  if (operation == "activity_list") {
    return(list(operation, spec$path, list(
      start = offset, limit = page_size, startDate = range$start, endDate = range$end,
      # Oldest first, so an activity uploaded during the read is added at the
      # end and does not shift the pages still to come.
      sortOrder = "asc", excludeChildren = "true"
    )))
  }
  if (spec$dates == "path") {
    return(list(operation, sprintf(spec$path, range$start, range$end)))
  }
  list(operation, spec$path, list(startDate = range$start, endDate = range$end))
}

is_activity_id <- function(id) !is.na(id) && grepl("^[1-9][0-9]*$", id)

garmin_get_activity <- function(client, activity_id) {
  operation <- "activity_detail"
  id <- garmin_id(activity_id)
  if (!is_activity_id(id)) {
    garmin_invalid(operation, "The activity identifier is not a positive whole number.")
  }
  body <- client$get(operation, sprintf(GARMIN_OPERATIONS$activity_detail$path, id))
  if (is.null(names(body))) {
    garmin_abort("invalid_response", operation, detail = "The body is not an object.")
  }
  record <- garmin_record(body, operation, client)
  if (!identical(record$source_record_id, id)) {
    garmin_abort("invalid_response", operation, detail = "Another activity was returned.")
  }
  record
}

# ---- Daily health data ----------------------------------------------------------

# One request for a range of local calendar dates, both ends included. A day
# without data has no record. Ranges beyond the limit are refused, not split.
garmin_daily <- function(client, operation = c("sleep_daily", "hrv_daily", "daily_summary",
                                               "weight"), start, end) {
  operation <- match.arg(operation)
  range <- garmin_date_range(operation, start, end, GARMIN_OPERATIONS[[operation]]$max_days)
  body <- do.call(client$get, garmin_range_request(operation, range))
  items <- garmin_items(operation, body)
  garmin_result(
    operation, lapply(items, garmin_record, operation = operation, client = client, range = range)
  )
}

# ---- Shared input and shape checks ----------------------------------------------

garmin_items <- function(operation, body) {
  key <- GARMIN_OPERATIONS[[operation]]$items
  if (is.null(body)) {
    return(list())
  }
  if (!is.null(key)) {
    body <- if (is.null(names(body))) NULL else body[[key]]
  }
  if (!is.list(body) || !is.null(names(body))) {
    garmin_abort("invalid_response", operation, detail = "The expected list is missing.")
  }
  body
}

garmin_date_range <- function(operation, start, end, max_days = NULL) {
  start <- garmin_date(start)
  end <- garmin_date(end)
  if (is.na(start) || is.na(end)) {
    garmin_invalid(operation, "Dates must be real dates written as YYYY-MM-DD.")
  }
  if (end < start) {
    garmin_invalid(operation, "The end date is before the start date.")
  }
  if (!is.null(max_days) && as.integer(end - start) + 1L > max_days) {
    garmin_invalid(operation, sprintf("The range is longer than %d days.", max_days))
  }
  list(start = format(start), end = format(end))
}

garmin_date <- function(value) {
  if (inherits(value, "Date") && length(value) == 1) {
    return(value)
  }
  text <- is.character(value) && length(value) == 1
  if (!text || !grepl("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", value)) {
    return(as.Date(NA))
  }
  as.Date(value, format = "%Y-%m-%d")
}

garmin_count <- function(operation, value, maximum) {
  whole <- is.numeric(value) && length(value) == 1 && is.finite(value) && value == floor(value)
  if (!whole || value < 1 || value > maximum) {
    garmin_invalid(operation, "A paging limit is out of range.")
  }
  value
}
