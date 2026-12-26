# One JSON object per line on stderr. Never log request bodies, database
# contents, or credentials.
log_event <- function(level, event, ...) {
  entry <- list(
    time = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    level = level,
    event = event,
    ...
  )
  message(jsonlite::toJSON(entry, auto_unbox = TRUE))
}
