# Which time zone tables this R installation uses. That can be another version than the system
# states: R on macOS brings its own. The version is what the tables say of themselves, and the
# fingerprint is a hash over all files. Together they name the rules. They do not preserve them:
# after an update, the old result can be explained, but only repeated if the old tables are kept.

timezone_cache <- new.env(parent = emptyenv())

# The folder that OlsonNames() and the conversions of R read.
timezone_folder <- function() {
  set <- Sys.getenv("TZDIR")
  bundled <- file.path(R.home("share"), "zoneinfo")
  if (set == "internal") {
    return(list(dir = bundled, origin = "bundled"))
  }
  if (set == "macOS") {
    return(list(dir = "/var/db/timezone/zoneinfo", origin = "system"))
  }
  if (nzchar(set)) {
    return(list(dir = set, origin = "configured"))
  }
  if (dir.exists(bundled)) {
    return(list(dir = bundled, origin = "bundled"))
  }
  list(dir = "/usr/share/zoneinfo", origin = "system")
}

# Read once in a process, because R itself keeps what it has read.
timezone_rules <- function(folder = timezone_folder()) {
  key <- paste0("rules:", folder$dir)
  if (is.null(timezone_cache[[key]])) {
    zones <- sort(suppressWarnings(OlsonNames()), method = "radix")
    zones <- zones[file.exists(file.path(folder$dir, zones))]
    files <- file.path(folder$dir, zones)
    # Without tables R takes every zone for UTC, without saying so.
    if (length(files) < 100) ingest_abort("time_zones_missing")
    hashes <- vapply(files, file_sha256, "", USE.NAMES = FALSE)
    version <- attr(OlsonNames(), "Version")
    timezone_cache[[key]] <- list(
      fingerprint = sha256_text(paste(zones, hashes, collapse = "\n")),
      version = if (is.null(version)) NA_character_ else version, origin = folder$origin,
      r_version = paste(R.version$major, R.version$minor, sep = ".")
    )
  }
  timezone_cache[[key]]
}

# The row for the present tables, added at their first use. Call inside a transaction.
timezone_rules_id <- function(con, tables = timezone_rules()) {
  db_execute(
    con, "INSERT INTO meta_timezone_rules (fingerprint, version, origin, r_version, first_used_at)
          SELECT ?1, ?2, ?3, ?4, ?5
          WHERE NOT EXISTS (SELECT 1 FROM meta_timezone_rules WHERE fingerprint = ?1)",
    tables$fingerprint, tables$version, tables$origin, tables$r_version, utc_now()
  )
  db_query(
    con, "SELECT timezone_rules_id AS id FROM meta_timezone_rules WHERE fingerprint = ?",
    tables$fingerprint
  )$id
}

# How many observations were last interpreted with other tables, or before they were recorded?
# `garmin_sync.R --revalidate` interprets them again. Nothing does so by itself.
outdated_time_zones <- function(con, tables = timezone_rules()) {
  db_query(
    con, "SELECT count(*) AS n FROM core_observations o
          JOIN core_observation_versions v ON v.observation_version_id = o.current_version_id
          WHERE o.domain = 'activity' AND coalesce(o.timezone_rules_id, v.timezone_rules_id) IS NOT
            (SELECT timezone_rules_id FROM meta_timezone_rules WHERE fingerprint = ?)",
    tables$fingerprint
  )$n
}
