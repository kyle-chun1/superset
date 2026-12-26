# What the interface may say about Garmin. It looks at settings and at the key
# file's permissions only: it never reads the key or contacts Garmin. No state
# claims a working connection, because M1.2 cannot establish one.
garmin_status <- function(config, source_root) {
  status <- if (!is.null(config$problem)) {
    "configuration_invalid"
  } else if (!config$enabled) {
    "disabled"
  } else {
    switch(garmin_key_file_problem(config$key_file, source_root) %||% "none",
      credential_missing = "not_configured",
      credential_invalid = "configuration_invalid",
      none = "live_unverified"
    )
  }
  list(status = status, live_verified = FALSE)
}

garmin_disabled <- function() list(status = "disabled", live_verified = FALSE)
