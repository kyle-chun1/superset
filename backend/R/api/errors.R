# Every error response has the same shape. Messages are fixed strings: internal
# details go to the server log only.
error_body <- function(code, message) {
  list(error = list(code = code, message = message))
}

# What a caller sends is never in the log as it is: a path can hold anything.
API_ROUTES <- c(
  "/api/v1/health", "/api/v1/session", "/api/v1/integrations/garmin/status", "/api/v1/sync/status"
)
route_label <- function(req) {
  if (isTRUE(req$PATH_INFO %in% API_ROUTES)) req$PATH_INFO else "other"
}
method_label <- function(req) {
  known <- c("GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS")
  if (isTRUE(req$REQUEST_METHOD %in% known)) req$REQUEST_METHOD else "other"
}

handle_error <- function(req, res, err) {
  log_event(
    "error", "unhandled_error",
    method = method_label(req), route = route_label(req), reason = safe_reason(err)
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
  res$setHeader("Allow", if (identical(route_label(req), "/api/v1/session")) "POST" else "GET")
  error_body("method_not_allowed", "This method is not supported for the resource.")
}
