# Build the HTTP API. Handlers translate between HTTP and services; they never
# touch the database directly. `check_database` is a function returning
# TRUE or FALSE. The other two return the body of a status response.
build_api <- function(check_database, read_garmin_status = garmin_disabled,
                      read_sync_status = function() stop("No synchronization status"),
                      hosts = allowed_hosts()) {
  api <- plumber::pr()
  api <- plumber::pr_set_serializer(
    api, plumber::serializer_unboxed_json(null = "null", na = "null")
  )
  api <- plumber::pr_set_docs(api, FALSE)
  api <- plumber::pr_set_debug(api, FALSE)
  api <- plumber::pr_set_error(api, handle_error)
  api <- plumber::pr_set_404(api, handle_not_found)
  api <- plumber::pr_filter(api, "response-headers", function(req, res) {
    res$setHeader("Cache-Control", "no-store")
    res$setHeader("X-Content-Type-Options", "nosniff")
    plumber::forward()
  })
  api <- plumber::pr_filter(api, "access", access_filter(hosts))
  api <- add_get(api, "/api/v1/health", health_handler(check_database))
  api <- add_get(api, "/api/v1/integrations/garmin/status", function(req, res) read_garmin_status())
  add_get(api, "/api/v1/sync/status", function(req, res) read_sync_status())
}

# Register a GET endpoint. The other methods are registered too because
# plumber's built-in 405 response cannot be changed to match our error shape.
add_get <- function(api, path, handler) {
  api <- plumber::pr_get(api, path, handler)
  other_methods <- c("POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS")
  plumber::pr_handle(api, other_methods, path, handle_method_not_allowed)
}

health_handler <- function(check_database) {
  function(req, res) {
    healthy <- isTRUE(check_database())
    if (!healthy) {
      res$status <- 503L
    }
    state <- if (healthy) "ok" else "unavailable"
    list(status = state, database = state)
  }
}
