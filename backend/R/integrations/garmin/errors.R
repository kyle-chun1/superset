# Every Garmin failure is one of these categories. The text is fixed, so nothing
# from a request, a response, a file path or an underlying library error can
# reach a log, an API response or a person's screen.
GARMIN_ERRORS <- list(
  integration_disabled = "The Garmin integration is disabled.",
  configuration_invalid = "The Garmin settings are invalid. Check the server log at startup.",
  credential_missing = "No Garmin API key file is available. Create one and set its location.",
  credential_invalid = "The Garmin API key file is unsafe or unusable. Check its permissions.",
  authentication_failed = "Garmin did not accept the API key. It may have expired or been deleted.",
  authorization_denied = "Garmin refused access to this data.",
  rate_limited = "Garmin's rate limit was reached. Try again later.",
  network_failure = "Garmin could not be reached.",
  timeout = "Garmin did not answer in time.",
  provider_unavailable = "Garmin reported a server problem. Try again later.",
  invalid_request = "The request to Garmin was not valid.",
  not_found = "Garmin has no such record.",
  invalid_response = "Garmin returned something this version does not understand.",
  response_too_large = "Garmin returned more data than allowed.",
  internal_integration_error = "The Garmin integration failed unexpectedly."
)
GARMIN_RETRYABLE <- c("rate_limited", "network_failure", "timeout", "provider_unavailable")

# `detail` must be a fixed string written in this code base, never outside data.
garmin_error <- function(category, operation = NA_character_, status = NA_integer_,
                         attempts = 0L, retry_after_seconds = NA_real_, detail = NULL) {
  stopifnot(category %in% names(GARMIN_ERRORS))
  structure(
    class = c(paste0("garmin_", category), "garmin_error", "error", "condition"),
    list(
      message = paste(c(GARMIN_ERRORS[[category]], detail), collapse = " "),
      call = NULL,
      category = category,
      operation = operation,
      status = status,
      retryable = category %in% GARMIN_RETRYABLE,
      attempts = attempts,
      retry_after_seconds = retry_after_seconds
    )
  )
}

garmin_abort <- function(...) stop(garmin_error(...))

garmin_invalid <- function(operation, detail) {
  garmin_abort("invalid_request", operation, detail = detail)
}
