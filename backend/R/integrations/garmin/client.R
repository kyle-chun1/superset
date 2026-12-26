# The authenticated client. It turns one documented read into parsed JSON.

# Creating a client contacts nobody. `send` is the injection point for tests.
garmin_client <- function(config, source_root = "..", send = NULL, clock = Sys.time,
                          sleep = Sys.sleep, jitter = stats::runif) {
  if (!is.null(config$problem)) garmin_abort("configuration_invalid")
  if (!config$enabled) garmin_abort("integration_disabled")
  if (is.null(send)) {
    # A test run must never be able to reach the real service.
    if (config$environment == "test") {
      garmin_abort("integration_disabled", detail = "Test runs cannot contact Garmin.")
    }
    send <- garmin_send
  }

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

  structure(class = "garmin_client", list(
    get = get, clock = clock,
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
  if (response$status == 204L) {
    return(NULL)
  }
  invalid <- function(detail) {
    garmin_abort("invalid_response", operation, response$status, detail = detail)
  }
  if (!grepl("^application/json *(;|$)", garmin_header(response, "Content-Type"))) {
    invalid("The content type is not JSON.")
  }
  if (length(response$body) == 0) invalid("The body is empty.")
  tryCatch(
    {
      text <- rawToChar(response$body)
      stopifnot(validUTF8(text))
      Encoding(text) <- "UTF-8"
      # Integers too large for a double stay exact, as text.
      jsonlite::parse_json(text, simplifyVector = FALSE, bigint_as_char = TRUE)
    },
    error = function(e) invalid("The body is not valid JSON.")
  )
}
