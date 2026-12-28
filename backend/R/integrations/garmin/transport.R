# HTTP access to Garmin. garmin_send() performs one request, and
# garmin_transport() adds the retry policy. Neither logs anything.

GARMIN_ORIGIN <- "https://personal.connectapi.garmin.com"
GARMIN_MAX_BYTES <- 10 * 1024^2
GARMIN_MAX_ATTEMPTS <- 3L
# Largest original activity file that is downloaded.
GARMIN_FILE_MAX_BYTES <- 50 * 1024^2
# Longest one logical request may take, including every retry and wait.
GARMIN_BUDGET_SECONDS <- 90

# Perform one request and return list(status, headers, body), or signal a
# classified error. This is the last gate before the network, so it checks the
# destination itself. `origin` and `max_bytes` exist for tests against a local
# server. No setting reaches them.
#
# With `request$sink`, a successful body goes there piece by piece instead of to memory, as
# it was sent and without unpacking. The sink is list(write, close), and close(FALSE)
# must discard everything after a failure.
garmin_send <- function(request, origin = GARMIN_ORIGIN, max_bytes = garmin_max_bytes(request)) {
  if (!grepl("^/[a-z]", request$path) || grepl("[^A-Za-z0-9/_-]", request$path)) {
    garmin_abort("internal_integration_error", request$operation)
  }
  req <- httr2::request(paste0(origin, request$path))
  req <- httr2::req_method(req, request$method)
  req <- httr2::req_url_query(req, !!!request$query)
  req <- httr2::req_headers_redacted(req, Authorization = request$authorization)
  req <- httr2::req_headers(req, Accept = request$accept)
  if (request$method == "POST") {
    req <- httr2::req_body_raw(req, raw(), type = "")
  }
  req <- httr2::req_error(req, is_error = function(response) FALSE)
  req <- httr2::req_timeout(req, request$timeout)
  # A redirect could carry the credential elsewhere, so none is followed.
  # An empty proxy means none, whatever the environment says.
  req <- httr2::req_options(
    req,
    followlocation = FALSE, ssl_verifypeer = TRUE, ssl_verifyhost = 2L, netrc = 0L, proxy = ""
  )
  to_sink <- !is.null(request$sink)
  if (to_sink) {
    # Without this, a small compressed transfer could unpack beyond the limit.
    req <- httr2::req_headers(req, `Accept-Encoding` = "identity")
    req <- httr2::req_options(req, http_content_decoding = 0L)
  }

  started <- proc.time()[["elapsed"]]
  expired <- function() proc.time()[["elapsed"]] - started >= request$timeout * 0.95
  tryCatch(
    {
      connection <- httr2::req_perform_connection(req)
      on.exit(close(connection))
      response <- list(
        status = httr2::resp_status(connection),
        headers = as.list(httr2::resp_headers(connection)),
        body = raw()
      )
      if (to_sink) {
        # The body of a failure is never read.
        if (response$status != 200L) {
          return(response)
        }
        declared <- check_file_headers(response, request$operation, max_bytes)
        complete <- FALSE
        on.exit(request$sink$close(complete), add = TRUE)
      }
      size <- 0
      while (!httr2::resp_stream_is_complete(connection)) {
        chunk <- httr2::resp_stream_raw(connection, kb = 64)
        size <- size + length(chunk)
        if (size > max_bytes) garmin_abort("response_too_large", request$operation)
        if (expired()) garmin_abort("timeout", request$operation)
        if (to_sink) {
          request$sink$write(chunk)
        } else {
          response$body <- c(response$body, chunk)
        }
      }
      if (to_sink) {
        if (size == 0 || !declared %in% c(NA, size)) {
          garmin_abort(
            "invalid_response", request$operation, 200L, detail = "The file is incomplete."
          )
        }
        complete <- TRUE
        response$size <- size
      }
      response
    },
    # One handler for both kinds: with two, the second would catch what the first
    # signals again. The library's error object holds the whole request, so it is
    # replaced and not attached. It does not separate a timeout from a refusal.
    error = function(e) {
      if (inherits(e, "garmin_error")) stop(e)
      garmin_abort(if (expired()) "timeout" else "network_failure", request$operation)
    }
  )
}

garmin_max_bytes <- function(request) {
  if (is.null(request$sink)) GARMIN_MAX_BYTES else GARMIN_FILE_MAX_BYTES
}

# Garmin documents the first type. The others are the usual ones for the same content.
GARMIN_FILE_TYPES <- c(
  "application/x-zip-compressed", "application/zip", "application/octet-stream",
  "application/vnd.ant.fit"
)

# Refuse a file from its headers alone. Returns the announced size, or NA without one.
check_file_headers <- function(response, operation, max_bytes) {
  invalid <- function(detail) garmin_abort("invalid_response", operation, 200L, detail = detail)
  if (!garmin_media_type(response) %in% GARMIN_FILE_TYPES) {
    invalid("The answer is not an activity file.")
  }
  if (!tolower(garmin_header(response, "Content-Encoding")) %in% c("", "identity")) {
    invalid("The file was sent in an unexpected encoding.")
  }
  size <- garmin_header(response, "Content-Length")
  if (!nzchar(size)) {
    return(NA_real_)
  }
  if (!grepl("^[0-9]{1,15}$", size)) invalid("The announced size is not valid.")
  if (as.numeric(size) > max_bytes) garmin_abort("response_too_large", operation)
  as.numeric(size)
}

# The media type without its parameters.
garmin_media_type <- function(response) {
  tolower(trimws(sub(";.*", "", garmin_header(response, "Content-Type"))))
}

# Returns function(request, retry) giving a successful response or signaling a
# classified error. The clock, sleep and jitter are arguments so that tests
# control time.
garmin_transport <- function(send = garmin_send, timeout_seconds = 30, clock = Sys.time,
                             sleep = Sys.sleep, jitter = stats::runif) {
  now <- function() as.numeric(clock())

  function(request, retry) {
    deadline <- now() + GARMIN_BUDGET_SECONDS
    attempt <- 0L
    repeat {
      attempt <- attempt + 1L
      request$timeout <- min(timeout_seconds, deadline - now())
      result <- tryCatch(send(request), garmin_error = identity)
      if (!inherits(result, "garmin_error")) {
        if (result$status %in% c(200L, 204L)) {
          return(result)
        }
        result <- garmin_status_error(result, request$operation, clock())
      }
      result$attempts <- attempt

      # HTTP 500 is Garmin's documented "unexpected" error. It is not known to be
      # temporary, so it is reported and not repeated.
      again <- retry && result$retryable && !identical(result$status, 500L) &&
        attempt < GARMIN_MAX_ATTEMPTS
      wait <- result$retry_after_seconds
      if (is.na(wait)) {
        # Doubling ceiling with random jitter, never below half of it.
        ceiling <- min(2^(attempt - 1), 8)
        wait <- ceiling * (0.5 + 0.5 * jitter(1))
      }
      # Give up rather than hang when the wait leaves no time for a request.
      if (!again || now() + wait >= deadline - 1) {
        stop(result)
      }
      sleep(wait)
    }
  }
}

garmin_status_error <- function(response, operation, now) {
  status <- as.integer(response$status)
  category <- if (status == 429L) {
    "rate_limited"
  } else if (status >= 500L) {
    "provider_unavailable"
  } else {
    switch(as.character(status),
      "400" = "invalid_request",
      "401" = "authentication_failed",
      "403" = "authorization_denied",
      "404" = "not_found",
      "invalid_response"
    )
  }
  garmin_error(
    category, operation, status,
    retry_after_seconds = parse_retry_after(garmin_header(response, "Retry-After"), now)
  )
}

garmin_header <- function(response, name) {
  value <- response$headers[tolower(names(response$headers)) == tolower(name)]
  if (length(value) == 0) "" else as.character(value[[1]])
}

# HTTP allows a number of seconds or a date. Anything else counts as absent.
parse_retry_after <- function(value, now) {
  value <- trimws(value)
  if (grepl("^[0-9]{1,9}$", value)) {
    return(as.numeric(value))
  }
  # Month names are matched by hand because strptime() depends on the locale.
  pattern <- "^[A-Z][a-z]{2}, ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) ([0-9:]{8}) GMT$"
  parts <- regmatches(value, regexec(pattern, value))[[1]]
  if (length(parts) == 0) {
    return(NA_real_)
  }
  text <- paste0(parts[4], "-", match(parts[3], month.abb), "-", parts[2], " ", parts[5])
  at <- as.POSIXct(text, format = "%Y-%m-%d %H:%M:%S", tz = "UTC")
  max(0, as.numeric(at) - as.numeric(now))
}
