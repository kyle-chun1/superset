# Every error response has the same shape. Messages are fixed strings: internal
# details go to the server log only.
error_body <- function(code, message) {
  list(error = list(code = code, message = message))
}

handle_error <- function(req, res, err) {
  log_event(
    "error", "unhandled_error",
    method = req$REQUEST_METHOD, path = req$PATH_INFO, reason = conditionMessage(err)
  )
  res$status <- 500L
  error_body("internal_error", "An unexpected error occurred.")
}

handle_not_found <- function(req, res) {
  res$status <- 404L
  error_body("not_found", "The requested resource does not exist.")
}

handle_method_not_allowed <- function(req, res) {
  res$status <- 405L
  res$setHeader("Allow", "GET")
  error_body("method_not_allowed", "This method is not supported for the resource.")
}
