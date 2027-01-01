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
M2_5_TABLES <- c(
  "sync_coordinator", "sync_runs", "sync_work", "sync_requests", "sync_coverage",
  "sync_absence_checks", "core_recording_checks"
)
M2_6_TABLES <- c(
  "meta_timezone_rules", "meta_ledger_generations", "meta_redactions", "meta_redacted_revisions",
  "meta_backups", "meta_restore_tests", "meta_integrity_checks", "meta_stage_authorizations",
  "meta_history_exception"
)

test_that("a clean database initializes and records its migrations", {
  config <- test_config(local_dir())
  applied <- initialize_database(config, migrations_dir)
  expect_equal(applied, read_migrations(migrations_dir)$name)

  with_database(config$db_path, function(con) {
    expected <- c("app_metadata", "schema_migrations", M2_2_TABLES, M2_3_TABLES, M2_4_TABLES,
                  M2_5_TABLES, M2_6_TABLES, "core_recording_states")
    expect_setequal(table_names(con), expected)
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
first_migrations <- function(count, env = parent.frame()) {
  dir <- local_dir(env)
  file.copy(read_migrations(migrations_dir)$path[seq_len(count)], dir)
  dir
}
older_database <- function(count, env = parent.frame()) {
  config <- test_config(local_dir(env))
  initialize_database(config, first_migrations(count, env))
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
    "0004_activity_recordings" = "7bef8279abd979b9eb47dc37e0c7ac55",
    "0005_synchronization" = "b0a3582fc13c917668de5a9582ac30fc"
    # 0006 is added here when M2.6 is accepted.
  )
  migrations <- read_migrations(migrations_dir)
  expect_equal(stats::setNames(migrations$checksum, migrations$name)[names(accepted)], accepted)
})

test_that("an upgrade keeps data, equals a new database and has a verified copy meanwhile", {
  config <- older_database(1)
  # The copy is there while the migrations run, and is kept here to look at.
  kept <- file.path(local_dir(), "copy.sqlite")
  original <- apply_migration
  withr::defer(assign("apply_migration", original, envir = globalenv()))
  assign("apply_migration", envir = globalenv(), function(con, migration) {
    if (database_file(con) == config$db_path) {
      copy <- copies_of(config)
      expect_length(copy, 1)
      expect_equal(format(file.mode(copy)), "600")
      expect_equal(format(file.mode(dirname(copy))), "700")
      file.copy(copy, kept)
    }
    original(con, migration)
  })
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
  # Nothing unencrypted stays after the success.
  expect_false(dir.exists(file.path(dirname(config$db_path), MIGRATION_COPIES)))
  con <- DBI::dbConnect(RSQLite::SQLite(), kept)
  on.exit(DBI::dbDisconnect(con), add = TRUE)
  expect_equal(table_names(con), c("app_metadata", "schema_migrations"))
  expect_equal(get_metadata(con, "note"), "SYNTHETIC kept")
  expect_equal(applied_migrations(con)$version, 1)

  # Nothing pending, so no other copy.
  assign("apply_migration", function(...) stop("not expected"), envir = globalenv())
  expect_length(initialize_database(config, migrations_dir), 0)
  expect_length(copies_of(config), 0)
})

# An older database with everything that its version stores. The rows are those that a new
# database gets, without what later migrations have added.
filled_database <- function(count, tables, env = parent.frame()) {
  new <- local_recording_store()
  save_recorded_detail(new, 1)
  ingest(new, "daily_summary", daily_page(daily_day(heartRate.restingValue = "50")), 1)
  normalize(new)
  if ("raw_sample_blocks" %in% tables) {
    save_file(new, "a.zip", 2)
    recordings(new)
  }
  config <- older_database(count, env)
  con <- DBI::dbConnect(RSQLite::SQLite(), config$db_path)
  on.exit(DBI::dbDisconnect(con), add = TRUE, after = FALSE)
  DBI::dbExecute(con, "ATTACH ? AS new", params = list(new$path))
  for (table in tables) {
    columns <- paste(DBI::dbListFields(con, table), collapse = ", ")
    DBI::dbExecute(
      con, sprintf("INSERT INTO main.%s (%s) SELECT %s FROM new.%s", table, columns, columns, table)
    )
  }
  config
}
accepted_database <- function(env = parent.frame()) {
  filled_database(4, c(M2_2_TABLES, M2_3_TABLES, M2_4_TABLES), env)
}

test_that("the upgrade for recordings adds four tables and changes nothing else", {
  tables <- c(M2_2_TABLES, M2_3_TABLES)
  config <- filled_database(3, tables)
  con <- open_database(config$db_path)
  contents <- function(con) {
    lapply(tables, function(table) DBI::dbGetQuery(con, sprintf("SELECT * FROM %s", table)))
  }
  before <- contents(con)
  schema <- schema_of(config$db_path)
  DBI::dbDisconnect(con)

  expect_equal(initialize_database(config, first_migrations(4)), "0004_activity_recordings")
  con <- open_database(config$db_path)
  on.exit(DBI::dbDisconnect(con))
  expect_equal(contents(con), before)
  after <- schema_of(config$db_path)
  added <- !after$name %in% schema$name
  expect_equal(as.list(after[!added, ]), as.list(schema))
  expect_setequal(after$name[added & after$type == "table"], M2_4_TABLES)
})

stored_in <- function(con) {
  tables <- c(M2_2_TABLES, M2_3_TABLES, M2_4_TABLES)
  lapply(stats::setNames(nm = tables), function(table) {
    content <- DBI::dbGetQuery(con, sprintf("SELECT * FROM %s", table))
    content[setdiff(names(content), "sync_work_id")]
  })
}

test_that("G1.3 to G1.5 and G1.9 the upgrade to M2.5 keeps every row and recording", {
  config <- accepted_database()
  before <- with_database(config$db_path, stored_in)
  expect_true(all(vapply(before[c("raw_sample_blocks", "core_activity_samples",
                                  "core_observation_lineage")], nrow, 1L) > 0))
  schema <- schema_of(config$db_path)
  expect_equal(initialize_database(config, first_migrations(5)), "0005_synchronization")
  con <- open_database(config$db_path)
  on.exit(DBI::dbDisconnect(con))
  expect_equal(stored_in(con), before)
  expect_equal(nrow(DBI::dbGetQuery(con, "PRAGMA foreign_key_check")), 0)
  expect_equal(DBI::dbGetQuery(con, "PRAGMA integrity_check")[[1]], "ok")
  after <- schema_of(config$db_path)
  # Only the table of batches has another column. Everything else is as it was.
  same <- after$name %in% setdiff(schema$name, "meta_ingestion_batches")
  expect_equal(as.list(after[same, ]), as.list(schema[schema$name != "meta_ingestion_batches", ]))
  expect_setequal(setdiff(after$name[after$type == "table"], schema$name), M2_5_TABLES)
  DBI::dbDisconnect(con)
  expect_equal(initialize_database(config, migrations_dir),
               c("0006_real_data_readiness", "0007_recovery_evidence"))
  con <- open_database(config$db_path)
  # Two tables have more columns. No row and no value has changed.
  now <- stored_in(con)
  for (table in names(before)) {
    expect_equal(now[[table]][names(before[[table]])], before[[table]], info = table)
  }

  # The recording stays in use. Nobody has checked yet whether it belongs to the activity, and
  # that is what is stated until the next interpretation.
  store <- list(
    con = con, path = config$db_path, rules = load_rules(definitions_dir), source_id = 1L
  )
  expect_equal(sql(store, "SELECT outcome FROM core_recording_states")$outcome, "unchecked")
  samples <- sql(store, "SELECT * FROM core_activity_samples")
  recordings(store)
  expect_equal(
    sql(store, "SELECT outcome FROM core_recording_states")$outcome, "partially_verified"
  )
  expect_equal(sql(store, "SELECT * FROM core_activity_samples"), samples)
  expect_sound_recordings(store)
})

test_that("G1.6 and G1.7 an upgrade that is killed leaves the old database, and can be repeated", {
  config <- accepted_database()
  before <- with_database(config$db_path, stored_in)
  # The same migration with a last statement that takes too long.
  slow <- local_dir()
  file.copy(read_migrations(migrations_dir)$path, slow)
  cat(
    "--> statement\nCREATE TABLE slow AS SELECT max(x) AS x FROM (WITH RECURSIVE c (x) AS",
    "(SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 1e11) SELECT x FROM c);\n",
    file = file.path(slow, "0005_synchronization.sql"), append = TRUE
  )
  process <- callr::r_bg(function(root, config, dir) {
    source(file.path(root, "R", "load.R"))
    load_backend(root)
    initialize_database(config, dir)
  }, list(backend_root, config, slow), env = c(SUPERSET_ENV = "test"))
  withr::defer(process$kill())
  until <- Sys.time() + 20
  while (length(copies_of(config)) == 0 && Sys.time() < until) Sys.sleep(0.05)
  Sys.sleep(0.7)
  expect_true(process$is_alive())
  process$kill()
  process$wait(5000)
  with_database(config$db_path, function(con) {
    expect_equal(applied_migrations(con)$version, 1:4)
    expect_length(intersect(table_names(con), c(M2_5_TABLES, "slow")), 0)
    expect_equal(stored_in(con), before)
  })
  expect_equal(
    initialize_database(config, migrations_dir),
    c("0005_synchronization", "0006_real_data_readiness", "0007_recovery_evidence")
  )
  with_database(config$db_path, function(con) {
    now <- stored_in(con)
    for (table in names(before)) {
      expect_equal(now[[table]][names(before[[table]])], before[[table]], info = table)
    }
  })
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
  # The copy of the failed upgrade stays for the owner to look at.
  expect_length(copies_of(config), 1)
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

test_that("a database with real data is upgraded only after a verified encrypted backup", {
  config <- accepted_database()
  with_database(config$db_path, function(con) {
    DBI::dbExecute(con, "UPDATE app_metadata SET value = 'development' WHERE key = 'environment'")
  })
  config$environment <- "development"
  before <- with_database(config$db_path, stored_in)
  untouched <- function() {
    with_database(config$db_path, function(con) {
      expect_equal(max(applied_migrations(con)$version), 4)
      expect_equal(stored_in(con), before)
    })
    expect_false(dir.exists(file.path(dirname(config$db_path), "migration-copies")))
  }
  backup <- list(
    dir = normalizePath(local_dir()), recipients = unname(identities()$keys[1:2]), problem = NULL
  )
  upgrade <- function(backup) initialize_database(config, migrations_dir, backup, repo_root)
  expect_maintenance_error("destination_unset", upgrade(NULL))
  untouched()
  expect_maintenance_error("destination_missing", upgrade(backup))
  untouched()
  # As if the two folders were on two disks.
  local_constant("volume_facts", separate_volumes)
  with_database(config$db_path, function(con) {
    set_up_destination(con, config, backup, repo_root)
  })
  broken <- backup
  broken$recipients <- character()
  expect_maintenance_error("recipients_invalid", upgrade(broken))
  untouched()
  expect_length(upgrade(backup), 3)
  made <- list_backups(backup$dir)
  expect_equal(made$kind, "migration")
  expect_true(made$sound)
  expect_false(dir.exists(file.path(dirname(config$db_path), "migration-copies")))
  with_database(config$db_path, function(con) {
    now <- stored_in(con)
    for (table in names(before)) {
      expect_equal(now[[table]][names(before[[table]])], before[[table]], info = table)
    }
  })
})
