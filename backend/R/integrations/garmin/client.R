# The authenticated client. It turns one documented read into parsed JSON.

# Creating a client contacts nobody. `send` is the injection point for tests. `limit`
# wraps it, so that a caller can restrict every request, including those for tokens.
garmin_client <- function(config, source_root = "..", send = NULL, clock = Sys.time,
                          sleep = Sys.sleep, jitter = stats::runif, limit = identity) {
  if (!is.null(config$problem)) garmin_abort("configuration_invalid")
  if (!config$enabled) garmin_abort("integration_disabled")
  if (is.null(send)) {
    # A test run must never be able to reach the real service.
    if (config$environment == "test") {
      garmin_abort("integration_disabled", detail = "Test runs cannot contact Garmin.")
    }
    send <- garmin_send
  }
  send <- limit(send)

  transport <- garmin_transport(send, config$timeout_seconds, clock, sleep, jitter)
  tokens <- garmin_token_manager(
    garmin_file_credentials(config$key_file, source_root), transport, clock
  )

  state <- new.env(parent = emptyenv())
  state$last_status <- NA_integer_

  attempt <- function(operation, path, query) {
    authorization <- paste("Bearer", tokens$get())
    tryCatch(
      transport(
        list(
          operation = operation, method = "GET", path = path, query = query,
          authorization = authorization, accept = "application/json"
        ),
        retry = TRUE
      ),
      garmin_authentication_failed = identity
    )
  }

  # Only GET requests to operations listed in GARMIN_OPERATIONS are possible.
  get <- function(operation, path, query = list()) {
    response <- attempt(operation, path, query)
    if (inherits(response, "garmin_error")) {
      # The token may have been revoked early. Renew it and replay once.
      tokens$invalidate()
      response <- attempt(operation, path, query)
      if (inherits(response, "garmin_error")) {
        tokens$refuse_key()
        stop(response)
      }
    }
    state$last_status <- response$status
    parse_garmin_json(response, operation)
  }

  # One attempt, without the retries and the replay of get(). For a caller that does both itself.
  once <- function(operation, path, query = list(), accept = "application/json", sink = NULL,
                   timeout_seconds = config$timeout_seconds) {
    response <- send(list(
      operation = operation, method = "GET", path = path, query = query,
      authorization = paste("Bearer", tokens$get()), accept = accept,
      sink = sink, timeout = timeout_seconds
    ))
    fine <- if (is.null(sink)) c(200L, 204L) else 200L
    if (!response$status %in% fine) stop(garmin_status_error(response, operation, clock()))
    response
  }

  # Each request for an original file is counted against an approved number.
  download <- function(operation, path, sink, timeout_seconds) {
    once(operation, path, accept = "*/*", sink = sink, timeout_seconds = timeout_seconds)
  }

  structure(class = "garmin_client", list(
    get = get, once = once, download = download, clock = clock,
    # Only the exchange of the key for a token. The token is not returned.
    authenticate = function() invisible(nzchar(tokens$get())),
    renew_token = tokens$invalidate, refuse_key = tokens$refuse_key,
    # HTTP status of the latest successful read: 200, or 204 for "no data".
    last_status = function() state$last_status
  ))
}

print.garmin_client <- function(x, ...) {
  cat("<garmin_client>\n")
  invisible(x)
}

# NULL means that Garmin answered "no data" (HTTP 204).
parse_garmin_json <- function(response, operation) {
  text <- garmin_json_text(response, operation)
  if (is.null(text)) {
    return(NULL)
  }
  tryCatch(
    # Integers too large for a double stay exact, as text.
    jsonlite::parse_json(text, simplifyVector = FALSE, bigint_as_char = TRUE),
    error = function(e) garmin_not_json(response, operation, "The body is not valid JSON.")
  )
}

# The unparsed answer, which storage needs, or NULL for "no data".
garmin_json_text <- function(response, operation) {
  if (response$status == 204L) {
    return(NULL)
  }
  if (!grepl("^application/json *(;|$)", garmin_header(response, "Content-Type"))) {
    garmin_not_json(response, operation, "The content type is not JSON.")
  }
  if (length(response$body) == 0) garmin_not_json(response, operation, "The body is empty.")
  # rawToChar() refuses a null character.
  text <- tryCatch(rawToChar(response$body), error = function(e) NULL)
  if (is.null(text) || !validUTF8(text)) {
    garmin_not_json(response, operation, "The body is not valid JSON.")
  }
  Encoding(text) <- "UTF-8"
  text
}

garmin_not_json <- function(response, operation, detail) {
  garmin_abort("invalid_response", operation, response$status, detail = detail)
}
