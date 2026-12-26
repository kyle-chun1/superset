test_that("a clean database initializes and records its migrations", {
  config <- test_config(local_dir())
  applied <- initialize_database(config, migrations_dir)
  expect_equal(applied, read_migrations(migrations_dir)$name)

  with_database(config$db_path, function(con) {
    expect_equal(table_names(con), c("app_metadata", "schema_migrations"))
    recorded <- DBI::dbGetQuery(con, "SELECT * FROM schema_migrations")
    expect_equal(recorded$version, 1)
    expect_match(recorded$applied_at, "^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}Z$")
  })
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
  write_migration(newer, "0002_more.sql", "CREATE TABLE more (x INTEGER)")

  expect_error(initialize_database(test_config(dir), newer), "belongs to the 'production'")
  with_database(test_config(dir)$db_path, function(con) {
    expect_equal(applied_migrations(con)$version, 1)
  })
})
