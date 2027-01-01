# Build the HTTP API. Handlers translate between HTTP and services; they never
# touch the database directly. `check_database` is a function returning
# TRUE or FALSE. The other two return the body of a status response.
build_api <- function(check_database, read_garmin_status = garmin_disabled,
                      read_sync_status = function() stop("No synchronization status"),
                      hosts = allowed_hosts(), access = new_access()) {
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
  api <- plumber::pr_filter(api, "session", session_filter(access))
  api <- add_get(api, "/api/v1/health", health_handler(check_database))
  api <- add_get(api, "/api/v1/integrations/garmin/status", function(req, res) read_garmin_status())
  api <- add_get(api, "/api/v1/sync/status", function(req, res) read_sync_status())
  api <- plumber::pr_post(api, "/api/v1/session", session_handler(access), parsers = NO_PARSERS)
  refuse_methods(api, "/api/v1/session", "POST")
}

# The framework leaves every body alone. It would write the type that a caller claims into the log,
# and fail in its own words.
NO_PARSERS <- structure(list(), class = "plumber_parsed_parsers")

# Register a GET endpoint. The other methods are registered too because
# plumber's built-in 405 response cannot be changed to match our error shape.
add_get <- function(api, path, handler) {
  refuse_methods(plumber::pr_get(api, path, handler, parsers = NO_PARSERS), path, "GET")
}
refuse_methods <- function(api, path, allowed) {
  methods <- c("GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS")
  plumber::pr_handle(
    api, setdiff(methods, allowed), path, handle_method_not_allowed, parsers = NO_PARSERS
  )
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
