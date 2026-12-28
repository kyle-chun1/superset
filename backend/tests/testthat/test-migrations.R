M2_2_TABLES <- c(
  "meta_sources", "meta_pipeline_versions", "meta_ingestion_batches", "meta_deletions",
  "meta_deletion_suppressions", "raw_records", "raw_record_revisions", "raw_retrievals",
  "raw_validations", "raw_validation_issues"
)
M2_3_TABLES <- c(
  "meta_metrics", "core_observations", "core_observation_versions", "core_observation_lineage",
  "core_measurement_status", "core_activities", "core_running_activities", "core_daily_health",
  "core_sleep_sessions", "core_body_measurements"
)
M2_4_TABLES <- c(
  "raw_sample_blocks", "core_activity_recordings", "core_activity_samples", "core_activity_laps"
)

test_that("a clean database initializes and records its migrations", {
  config <- test_config(local_dir())
  applied <- initialize_database(config, migrations_dir)
  expect_equal(applied, read_migrations(migrations_dir)$name)

  with_database(config$db_path, function(con) {
    expected <- c("app_metadata", "schema_migrations", M2_2_TABLES, M2_3_TABLES, M2_4_TABLES)
    expect_equal(table_names(con), sort(expected))
    recorded <- DBI::dbGetQuery(con, "SELECT * FROM schema_migrations")
    expect_equal(recorded$version, seq_along(applied))
    expect_match(recorded$applied_at, "^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}Z$")
  })
  # Nothing existed before, so there was nothing to copy.
  expect_false(dir.exists(file.path(dirname(config$db_path), MIGRATION_COPIES)))
})

test_that("repeated initialization changes nothing and keeps data", {
  config <- test_config(local_dir())
  initialize_database(config, migrations_dir)
  snapshot <- function() {
    with_database(config$db_path, function(con) {
      list(
        DBI::dbGetQuery(con, "SELECT * FROM schema_migrations"),
        DBI::dbGetQuery(con, "SELECT * FROM app_metadata ORDER BY key")
      )
    })
  }
  with_database(config$db_path, function(con) set_metadata_once(con, "note", "kept"))
  before <- snapshot()
  expect_length(initialize_database(config, migrations_dir), 0)
  expect_equal(snapshot(), before)
})

test_that("a failed migration leaves no schema change and no record", {
  dir <- local_dir()
  write_migration(dir, "0001_good.sql", "CREATE TABLE good (id INTEGER)")
  write_migration(
    dir, "0002_bad.sql",
    "CREATE TABLE partial (id INTEGER)",
    "INSERT INTO good VALUES (1)",
    "INSERT INTO no_such_table VALUES (1)"
  )
  with_database(file.path(dir, "x.sqlite"), create = TRUE, function(con) {
    expect_error(migrate_database(con, dir), "0002_bad failed.*no_such_table")
    expect_equal(table_names(con), c("good", "schema_migrations"))
    expect_equal(applied_migrations(con)$version, 1)
    expect_equal(DBI::dbGetQuery(con, "SELECT count(*) n FROM good")$n, 0)

    # Once corrected, the same migration applies cleanly.
    write_migration(dir, "0002_bad.sql", "CREATE TABLE partial (id INTEGER)")
    expect_equal(migrate_database(con, dir), "0002_bad")
    expect_equal(applied_migrations(con)$version, 1:2)
  })
})

test_that("unsafe migration contents are rejected and rolled back", {
  expect_rejected <- function(pattern, ...) {
    dir <- local_dir()
    write_migration(dir, "0001_unsafe.sql", ...)
    with_database(file.path(dir, "x.sqlite"), create = TRUE, function(con) {
      expect_error(migrate_database(con, dir), pattern)
      expect_equal(nrow(applied_migrations(con)), 0)
      expect_equal(table_names(con), "schema_migrations")
    })
  }
  # A forgotten separator would otherwise silently drop the second statement.
  expect_rejected("failed", "CREATE TABLE a (x INTEGER); CREATE TABLE b (x INTEGER);")
  expect_rejected("transaction control", "ROLLBACK", "CREATE TABLE a (x INTEGER)")
  expect_rejected(
    "foreign key violations",
    "CREATE TABLE p (id INTEGER PRIMARY KEY)",
    "CREATE TABLE c (p INTEGER REFERENCES p (id) DEFERRABLE INITIALLY DEFERRED)",
    "INSERT INTO c VALUES (9)"
  )
})

test_that("statements containing semicolons survive splitting", {
  dir <- local_dir()
  write_migration(
    dir, "0001_trigger.sql",
    "CREATE TABLE t (x INTEGER)",
    "CREATE TRIGGER tr AFTER INSERT ON t BEGIN UPDATE t SET x = 1; UPDATE t SET x = x + 1; END"
  )
  with_database(file.path(dir, "x.sqlite"), create = TRUE, function(con) {
    migrate_database(con, dir)
    DBI::dbExecute(con, "INSERT INTO t VALUES (0)")
    expect_equal(DBI::dbGetQuery(con, "SELECT x FROM t")$x, 2)
  })
})

test_that("history that does not match the files is refused", {
  dir <- local_dir()
  write_migration(dir, "0001_a.sql", "CREATE TABLE a (x INTEGER)")
  write_migration(dir, "0002_b.sql", "CREATE TABLE b (x INTEGER)")
  with_database(file.path(dir, "x.sqlite"), create = TRUE, function(con) {
    migrate_database(con, dir)
    write_migration(dir, "0002_b.sql", "CREATE TABLE b (x TEXT)")
    expect_error(migrate_database(con, dir), "has changed")
    unlink(file.path(dir, "0002_b.sql"))
    expect_error(migrate_database(con, dir), "does not know")
  })
})

test_that("migration files must be well named and gapless", {
  dir <- local_dir()
  expect_error(read_migrations(dir), "No migrations")
  write_migration(dir, "0002_b.sql", "SELECT 1")
  expect_error(read_migrations(dir), "without gaps")
  write_migration(dir, "one.sql", "SELECT 1")
  expect_error(read_migrations(dir), "must be named")
})

test_that("a database is refused by any other environment, unchanged", {
  dir <- local_dir()
  initialize_database(test_config(dir, "production"), migrations_dir)
  newer <- local_dir()
  file.copy(list.files(migrations_dir, full.names = TRUE), newer)
  known <- nrow(read_migrations(newer))
  write_migration(newer, sprintf("%04d_more.sql", known + 1), "CREATE TABLE more (x INTEGER)")

  expect_error(initialize_database(test_config(dir), newer), "belongs to the 'production'")
  with_database(test_config(dir)$db_path, function(con) {
    expect_equal(applied_migrations(con)$version, seq_len(known))
  })
})

# ---- Upgrading a database that already exists -----------------------------------

# A database as an earlier version of Superset left it, with its first migrations.
older_database <- function(count, env = parent.frame()) {
  config <- test_config(local_dir(env))
  dir <- local_dir(env)
  file.copy(read_migrations(migrations_dir)$path[seq_len(count)], dir)
  initialize_database(config, dir)
  with_database(config$db_path, function(con) set_metadata_once(con, "note", "SYNTHETIC kept"))
  config
}
schema_of <- function(path) {
  with_database(path, function(con) {
    DBI::dbGetQuery(con, "SELECT type, name, sql FROM sqlite_schema ORDER BY name")
  })
}
copies_of <- function(config) {
  list.files(file.path(dirname(config$db_path), MIGRATION_COPIES), full.names = TRUE)
}

test_that("applied migrations are never edited", {
  # Recorded when each migration was accepted.
  accepted <- c(
    "0001_app_metadata" = "704f4ce64f9b25b8de787149afa352d1",
    "0002_raw_persistence" = "209d09ce5f1dd7f4be3cc539fc07df3b",
    "0003_canonical_observations" = "5dafcc3968287ec2c86c1ff2fdaa31a0",
    "0004_activity_recordings" = "7bef8279abd979b9eb47dc37e0c7ac55"
  )
  migrations <- read_migrations(migrations_dir)
  expect_equal(stats::setNames(migrations$checksum, migrations$name)[names(accepted)], accepted)
})

test_that("an upgrade keeps data, equals a new database and leaves a verified copy", {
  config <- older_database(1)
  expect_equal(
    initialize_database(config, migrations_dir), read_migrations(migrations_dir)$name[-1]
  )
  fresh <- test_config(local_dir())
  initialize_database(fresh, migrations_dir)
  expect_equal(schema_of(config$db_path), schema_of(fresh$db_path))

  with_database(config$db_path, function(con) {
    expect_equal(get_metadata(con, "note"), "SYNTHETIC kept")
    expect_no_error(check_integrity(con))
  })
  copy <- copies_of(config)
  expect_length(copy, 1)
  expect_equal(format(file.mode(copy)), "600")
  expect_equal(format(file.mode(dirname(copy))), "700")
  con <- DBI::dbConnect(RSQLite::SQLite(), copy)
  on.exit(DBI::dbDisconnect(con), add = TRUE)
  expect_equal(table_names(con), c("app_metadata", "schema_migrations"))
  expect_equal(get_metadata(con, "note"), "SYNTHETIC kept")
  expect_equal(applied_migrations(con)$version, 1)

  # Nothing pending, so no other copy.
  initialize_database(config, migrations_dir)
  expect_length(copies_of(config), 1)
})

test_that("the upgrade for recordings adds four tables and changes nothing else", {
  config <- older_database(3)
  con <- open_database(config$db_path)
  store <- list(con = con, path = config$db_path, rules = load_rules(definitions_dir),
                source_id = ensure_source(con, "garmin"))
  save_list(store, 0)
  normalize(store)
  tables <- c(M2_2_TABLES, M2_3_TABLES)
  contents <- function(con) {
    lapply(tables, function(table) DBI::dbGetQuery(con, sprintf("SELECT * FROM %s", table)))
  }
  before <- contents(con)
  schema <- schema_of(config$db_path)
  DBI::dbDisconnect(con)

  expect_equal(initialize_database(config, migrations_dir), "0004_activity_recordings")
  con <- open_database(config$db_path)
  on.exit(DBI::dbDisconnect(con))
  expect_equal(contents(con), before)
  after <- schema_of(config$db_path)
  added <- !after$name %in% schema$name
  expect_equal(as.list(after[!added, ]), as.list(schema))
  expect_setequal(after$name[added & after$type == "table"], M2_4_TABLES)
  # The upgraded database takes a recording like a new one.
  store$con <- con
  save_file(store, "a.zip", 1)
  expect_equal(recordings(store)$outcome, "created")
  expect_sound_recordings(store)
})

test_that("no migration runs unless its copy was made and checked", {
  replace_function <- function(name, value, env = parent.frame()) {
    withr::defer(assign(name, original, envir = globalenv()), envir = env)
    original <- get(name, envir = globalenv())
    assign(name, value, envir = globalenv())
  }
  expect_untouched <- function(config, pattern) {
    expect_error(initialize_database(config, migrations_dir), pattern)
    with_database(config$db_path, function(con) expect_equal(applied_migrations(con)$version, 1))
    expect_length(copies_of(config), 0)
  }
  local({
    replace_function("free_bytes", function(dir) 10)
    expect_untouched(older_database(1), "not enough free disk space")
  })
  local({
    counts <- table_row_counts
    replace_function("table_row_counts", function(con, schema = "main") {
      counts(con, schema) + (schema != "main")
    })
    expect_untouched(older_database(1), "differs from the database")
  })
  blocked <- older_database(1)
  writeLines("SYNTHETIC", file.path(dirname(blocked$db_path), MIGRATION_COPIES))
  expect_error(initialize_database(blocked, migrations_dir))
  with_database(blocked$db_path, function(con) expect_equal(applied_migrations(con)$version, 1))
})

test_that("a failed upgrade rolls back, keeps the copy and can be repeated", {
  config <- older_database(1)
  dir <- local_dir()
  file.copy(read_migrations(migrations_dir)$path[1], dir)
  write_migration(
    dir, "0002_bad.sql", "CREATE TABLE half (x INTEGER)", "DELETE FROM app_metadata"
  )
  expect_error(initialize_database(config, dir), "number of rows")
  with_database(config$db_path, function(con) {
    expect_equal(table_names(con), c("app_metadata", "schema_migrations"))
    expect_equal(get_metadata(con, "note"), "SYNTHETIC kept")
  })
  expect_length(copies_of(config), 1)
  expect_length(
    initialize_database(config, migrations_dir), nrow(read_migrations(migrations_dir)) - 1
  )
  expect_length(copies_of(config), 2)
})

test_that("a damaged database is not migrated", {
  config <- older_database(1)
  size <- file.size(config$db_path)
  file <- file(config$db_path, "r+b")
  seek(file, size - 4096, rw = "write")
  writeBin(as.raw(rep(255, 4096)), file)
  close(file)
  expect_error(initialize_database(config, migrations_dir))
  expect_length(copies_of(config), 0)
})
