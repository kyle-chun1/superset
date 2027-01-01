# Which time zone tables were used, and what follows when they change.

other_tables <- function(env = parent.frame()) {
  present <- timezone_rules()
  present$fingerprint <- strrep("b", 64)
  present$version <- "2031a"
  force(present)
  local_constant("timezone_rules", function(...) present, env)
}

test_that("the tables are named exactly, and a changed file changes the name", {
  found <- timezone_rules()
  expect_match(found$fingerprint, "^[0-9a-f]{64}$")
  expect_match(found$version, "^[0-9]{4}[a-z]$")
  # A copy in another place is the same tables. One other byte is not.
  dir <- file.path(local_dir(), "zones")
  dir.create(dir)
  file.copy(list.files(timezone_folder()$dir, full.names = TRUE), dir, recursive = TRUE)
  place <- function() list(dir = dir, origin = "configured")
  expect_equal(timezone_rules(place())$fingerprint, found$fingerprint)
  rm(list = paste0("rules:", dir), envir = timezone_cache)
  cat("x", file = file.path(dir, "America", "New_York"), append = TRUE)
  expect_false(timezone_rules(place())$fingerprint == found$fingerprint)
  # Without tables R would take every zone for UTC.
  expect_error(timezone_rules(list(dir = local_dir(), origin = "configured")),
               class = "ingest_time_zones_missing")
})

test_that("each interpretation names its tables, and new ones change nothing by themselves", {
  store <- local_store()
  save_detail(store, 0, timeZoneUnitDTO.timeZone = quoted("America/New_York"))
  normalize(store)
  before <- versions(store)
  expect_equal(count_rows(store, "meta_timezone_rules"), 1)
  expect_equal(sql(store, "SELECT timezone_rules_id AS id FROM core_observation_versions")$id, 1)
  expect_equal(outdated_time_zones(store$con), 0)

  other_tables()
  # Reading the same record again, as synchronization does.
  again <- save_detail(store, 1, timeZoneUnitDTO.timeZone = quoted("America/New_York"))
  normalize_batch(store$con, store$rules, again[["batch_id"]])
  expect_equal(versions(store), before)
  expect_equal(outdated_time_zones(store$con), 1)
  # All interpretations again, which only the owner starts. The same result makes no new version.
  normalize(store)
  expect_equal(versions(store), before)
  expect_equal(outdated_time_zones(store$con), 0)
  expect_equal(count_rows(store, "meta_timezone_rules"), 2)
})

test_that("a version from before this was recorded stays unknown", {
  store <- local_store()
  save_detail(store, 0)
  normalize(store)
  tamper(store, "UPDATE core_observation_versions SET timezone_rules_id = NULL")
  run_sql(store, "UPDATE core_observations SET timezone_rules_id = NULL")
  again <- save_detail(store, 1)
  normalize_batch(store$con, store$rules, again[["batch_id"]])
  stated <- sql(store, "SELECT timezone_rules_id AS id FROM core_observation_versions")$id
  expect_true(is.na(stated))
  expect_equal(outdated_time_zones(store$con), 1)
})
