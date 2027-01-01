# The measurement dictionary: what each canonical measurement means, where it comes
# from, and how it is converted. Files are in definitions/dictionary/.

METRIC_ORIGINS <- c("direct", "device_aggregate", "provider_estimate", "manual", "derived")
EVIDENCE_STATUSES <- c("unresolved", "documented", "verified")

# Returns the version, the metrics of each domain, and the map of activity types.
load_dictionary <- function(definitions_dir, version) {
  dir <- file.path(definitions_dir, "dictionary", version)
  files <- sort(list.files(dir, pattern = "[.]json$", full.names = TRUE), method = "radix")
  types <- basename(files) == "activity_types.json"
  if (!grepl("^[0-9]+$", version) || sum(types) != 1 || length(files) < 2) {
    ingest_abort("definition_invalid")
  }
  domains <- lapply(files[!types], read_definition)
  names(domains) <- vapply(domains, `[[`, "", "domain")
  for (metric in unlist(lapply(domains, `[[`, "metrics"), recursive = FALSE)) {
    check_metric(metric)
  }
  list(
    version = version, domains = domains,
    activity_types = unlist(read_definition(files[types])$types)
  )
}

# Only what the code relies on. The tests check the meaning of the entries.
check_metric <- function(metric, conversions = names(CONVERSIONS)) {
  used <- vapply(metric$sources, function(s) is.null(s$conversion), TRUE)
  valid <- metric$status %in% EVIDENCE_STATUSES &&
    all(unlist(lapply(metric$sources, `[[`, "conversion")) %in% conversions) &&
    all(unlist(metric$validation) %in% names(VALIDATION_RULES)) &&
    if (is.null(metric$column)) {
      metric$status == "unresolved" && all(used)
    } else {
      grepl("^core_[a-z_]+[.][a-z0-9_]+$", metric$column) &&
        metric$status != "unresolved" && !any(used)
    }
  if (!valid) {
    ingest_abort("definition_invalid")
  }
}

# Metrics that have a canonical column.
usable_metrics <- function(dictionary, domain) {
  Filter(function(metric) !is.null(metric$column), dictionary$domains[[domain]]$metrics)
}

# Lets other tables refer to a metric. Existing rows are kept.
register_metrics <- function(con, dictionary) {
  metrics <- lapply(dictionary$domains, function(domain) {
    lapply(domain$metrics, function(metric) c(metric$metric, domain$domain))
  })
  # One statement, because this is done before every interpretation.
  db_execute(
    con, "INSERT INTO meta_metrics (metric_key, domain, since)
            SELECT value ->> 0, value ->> 1, ? FROM json_each(?) WHERE true ORDER BY key
          ON CONFLICT (metric_key) DO NOTHING",
    dictionary$version, as.character(jsonlite::toJSON(unlist(unname(metrics), recursive = FALSE)))
  )
}

# ---- Documentation ----------------------------------------------------------------

# The text of docs/database/measurements.md.
measurements_document <- function(dictionary, recordings) {
  or_dash <- function(x) if (is.null(x)) "-" else x
  code <- function(x) paste0("`", x, "`")
  source_text <- function(source, stated) {
    unit <- if (stated && !is.null(source$unit)) paste0(" (", source$unit, ")") else ""
    converted <- !is.null(source$conversion) &&
      !source$conversion %in% c("identity", "text", "boolean")
    paste0(
      code(paste0(source$operation, ".", source$path)), unit,
      if (converted) paste0(", ", source$conversion)
    )
  }
  row <- function(...) paste0("| ", paste(..., sep = " | "), " |")
  section <- function(domain, sources) {
    usable <- vapply(domain$metrics, function(m) !is.null(m$column), TRUE)
    stored <- vapply(domain$metrics[usable], function(m) {
      row(
        code(m$metric), paste0("**", m$label, ".** ", m$definition), code(m$column),
        or_dash(m$canonical$unit), gsub("_", " ", m$origin),
        paste(vapply(m$sources, source_text, "", TRUE), collapse = "<br>"),
        or_dash(if (length(m$validation) > 0) gsub("_", " ", paste(m$validation, collapse = ", "))),
        m$status, or_dash(m$limitations)
      )
    }, "")
    open <- vapply(domain$metrics[!usable], function(m) {
      row(
        code(m$metric), paste0("**", m$label, ".** ", m$definition),
        paste(vapply(m$sources, source_text, "", FALSE), collapse = "<br>"), m$needed, m$milestone
      )
    }, "")
    raw <- vapply(domain$raw_only, function(r) {
      row(r$reason, code(r$operation), paste(code(unlist(r$paths)), collapse = ", "))
    }, "")
    c(
      paste0("## ", domain$domain), "", paste0("One row is ", domain$unit_of_observation, "."), "",
      if (length(stored) > 0) {
        c(
          paste(
            "| Metric | Meaning | Column | Unit | Origin |", sources, "| Checks |",
            "Evidence | Limits |"
          ),
          "|---|---|---|---|---|---|---|---|---|", stored, ""
        )
      },
      if (length(open) > 0) {
        c(
          "**Unresolved.** No canonical column. The value stays in the raw layer.", "",
          "| Metric | Meaning | Source | Needed | Milestone |", "|---|---|---|---|---|", open, ""
        )
      },
      if (length(raw) > 0) {
        c("**Raw layer only.**", "", "| Why | Operation | Paths |", "|---|---|---|", raw, "")
      }
    )
  }
  types <- dictionary$activity_types
  c(
    "# Measurements", "",
    paste0(
      "Generated from `backend/definitions/dictionary/", dictionary$version,
      "/` and `", recordings$version, "/` by `make measurements`. Do not edit."
    ),
    "The rules are in the [measurement dictionary](measurement-dictionary.md).", "",
    "**`documented` means that Garmin states the meaning and unit.** No value has been compared",
    "with Garmin's own display, so nothing is `verified`.", "",
    unlist(lapply(dictionary$domains, section, "Sources, first one first"), use.names = FALSE),
    # A second source is a fraction or another form of the same value, never a replacement.
    unlist(lapply(recordings$domains, section, "Sources"), use.names = FALSE),
    "## Activity types", "",
    "Any other key becomes `unknown` and keeps its source key.", "",
    "| Garmin's key | superset's type |", "|---|---|", row(code(names(types)), code(types))
  )
}
