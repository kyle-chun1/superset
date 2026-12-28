dictionary <- load_dictionary(definitions_dir, "1")
metrics <- unlist(lapply(unname(dictionary$domains), `[[`, "metrics"), recursive = FALSE)
names(metrics) <- vapply(metrics, `[[`, "", "metric")
usable <- Filter(function(m) !is.null(m$column), metrics)

# Columns that are identity, context or bookkeeping and not measurements.
STRUCTURAL_COLUMNS <- c(
  "observation_id", "domain", "external_id", "activity_type", "local_date", "utc_offset_s",
  "zone_basis", "utc_offset_start_s", "utc_offset_end_s", "sleep_date", "time_precision"
)

test_that("every entry is complete and uses only known words", {
  expect_false(anyDuplicated(names(metrics)) > 0)
  expect_gt(length(metrics), 90)
  for (metric in metrics) {
    name <- metric$metric
    expect_match(name, "^[a-z]+(_[a-z]+)*[.][a-z0-9_]+$")
    for (field in c("label", "definition")) expect_true(nzchar(metric[[field]]), info = name)
    expect_true(metric$origin %in% METRIC_ORIGINS, info = name)
    expect_match(metric$evidence$reference, "Garmin OpenAPI 1.0.0")
    expect_gt(length(metric$sources), 0)
    # No real value has been compared, so nothing may claim it.
    expect_true(metric$status %in% c("unresolved", "documented"), info = name)
    if (metric$status == "unresolved") {
      expect_true(nzchar(metric$needed) && grepl("^M[0-9]", metric$milestone), info = name)
      expect_true(all(vapply(metric$sources, function(s) is.null(s$unit), TRUE)), info = name)
    } else {
      expect_true(metric$canonical$type %in% c("real", "integer", "text", "boolean"), info = name)
      expect_true(is.null(metric$canonical$unit) || metric$canonical$unit %in% UNITS, info = name)
    }
  }
})

test_that("the metrics without a known unit have no column", {
  open <- names(metrics)[vapply(metrics, `[[`, "", "status") == "unresolved"]
  expect_setequal(open, c(
    paste0("activity.", c(
      "training_load", "aerobic_effect", "anaerobic_effect", "vo2max_estimate", "vertical_ratio"
    )),
    paste0("daily_health.", c("active_energy", "resting_energy", "total_energy")),
    paste0("daily_health.", c("avg", "min", "max"), "_respiration"),
    paste0("sleep.", c("start", "end"), rep(c("_utc", "_local"), each = 2)),
    paste0("sleep.avg_", c("hr", "respiration", "spo2")),
    paste0("hrv.", c(
      "nightly_avg", "nightly_5min_high", "weekly_avg", "baseline_low_upper",
      "baseline_balanced_low", "baseline_balanced_upper"
    )),
    paste0("body.", c("fat", "water", "bone_mass", "muscle_mass", "bmi"))
  ))
  expect_true(all(vapply(metrics[open], function(m) is.null(m$column), TRUE)))
})

test_that("units, types and conversions fit together", {
  same <- function(a, b) identical(a, b)
  for (metric in usable) {
    for (source in metric$sources) {
      conversion <- CONVERSIONS[[source$conversion]]
      info <- paste(metric$metric, source$path)
      expect_true(is.null(source$unit) || source$unit %in% SOURCE_UNITS, info = info)
      if (is.na(conversion$from)) {
        expect_true(same(source$unit, metric$canonical$unit), info = info)
      } else {
        expect_equal(c(source$unit, metric$canonical$unit), c(conversion$from, conversion$to))
      }
      wanted <- switch(metric$canonical$type,
        real = , integer = "number", boolean = "boolean", text = c("text", "number")
      )
      expect_true(source$type %in% wanted, info = info)
    }
    rules <- unlist(metric$validation)
    if (metric$canonical$type %in% c("real", "integer")) expect_true("finite" %in% rules)
    if (metric$canonical$type == "integer") expect_true("whole" %in% rules)
  }
})

test_that("each approved path is used once, with its approved type", {
  policy <- load_storage_policy(definitions_dir, "1")
  approved <- unlist(lapply(names(policy), function(op) paste(op, names(policy[[op]]$fields))))
  sources <- unlist(lapply(metrics, `[[`, "sources"), recursive = FALSE)
  mapped <- vapply(sources, function(s) paste(s$operation, s$path), "")
  raw <- unlist(lapply(dictionary$domains, function(domain) {
    lapply(domain$raw_only, function(r) paste(r$operation, unlist(r$paths)))
  }))
  used <- unname(c(mapped, raw))
  expect_false(anyDuplicated(used) > 0)
  expect_setequal(used, approved)
  for (source in sources) {
    expect_equal(source$type, policy[[source$operation]]$fields[[source$path]])
  }
})

test_that("each measurement column has one entry, and the types agree", {
  store <- local_store()
  tables <- c(vapply(CANONICAL_TABLES, `[[`, "", "table"), RUNNING_TABLE)
  columns <- do.call(rbind, lapply(tables, function(table) {
    cbind(table = table, sql(store, "SELECT name, type FROM pragma_table_info('%s')", table))
  }))
  columns <- columns[!columns$name %in% STRUCTURAL_COLUMNS | columns$table ==
                       "core_body_measurements" & columns$name == "local_date", ]
  names <- paste(columns$table, columns$name, sep = ".")
  mapped <- vapply(usable, `[[`, "", "column")
  expect_false(anyDuplicated(mapped) > 0)
  expect_setequal(mapped, names)
  types <- c(real = "REAL", integer = "INTEGER", boolean = "INTEGER", text = "TEXT")
  for (metric in usable) {
    expect_equal(columns$type[names == metric$column], types[[metric$canonical$type]])
  }
})

test_that("invalid dictionaries are refused", {
  edited <- function(pattern, replacement) {
    dir <- local_dir(parent.frame())
    file.copy(definitions_dir, dir, recursive = TRUE)
    file <- file.path(dir, "definitions", "dictionary", "1", "body_measurement.json")
    lines <- readLines(file)
    expect_true(any(grepl(pattern, lines)))
    writeLines(sub(pattern, replacement, lines), file)
    expect_error(
      load_dictionary(file.path(dir, "definitions"), "1"), class = "ingest_definition_invalid"
    )
  }
  edited('"conversion": "identity"', '"conversion": "x * 2"')
  edited('"positive"', '"system"')
  edited('"documented",', '"certain",')
  edited('"column": null', '"column": "core_body_measurements.fat"')
  edited('"core_body_measurements.body_mass_kg"', '"core_x.y = 1; DROP TABLE z"')
  expect_error(load_dictionary(definitions_dir, "2"), class = "ingest_definition_invalid")
})

test_that("a dictionary that has processed data is not edited", {
  # Change this hash only together with a new version folder.
  expect_equal(
    definitions_sha256(definitions_dir, "dictionary/1"),
    "68aa2a77423805a0a3d233bde384613aa74a99e73b1c8fc000904169dc902ce5"
  )
})

test_that("the generated document is up to date", {
  # Run "make measurements" if this fails.
  file <- file.path(backend_root, "..", "docs", "database", "measurements.md")
  document <- measurements_document(dictionary, load_fit_dictionary(definitions_dir, "fit/1"))
  expect_equal(readLines(file, encoding = "UTF-8"), enc2utf8(document))
})
