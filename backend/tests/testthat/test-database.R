test_that("connections use the required settings", {
  path <- file.path(local_dir(), "x.sqlite")
  with_database(path, create = TRUE, function(con) NULL)
  with_database(path, function(con) {
    pragma <- function(name) DBI::dbGetQuery(con, paste("PRAGMA", name))[[1]]
    expect_equal(pragma("foreign_keys"), 1)
    expect_equal(pragma("journal_mode"), "wal")
    expect_equal(pragma("synchronous"), 2)
  })
})

test_that("a missing database is an error, not a new empty file", {
  path <- file.path(local_dir(), "missing.sqlite")
  expect_error(with_database(path, function(con) NULL), "does not exist")
  expect_false(file.exists(path))
})

test_that("connections close even when the work fails", {
  path <- file.path(local_dir(), "x.sqlite")
  leaked <- NULL
  expect_error(with_database(path, create = TRUE, function(con) {
    leaked <<- con
    stop("boom")
  }), "boom")
  expect_false(DBI::dbIsValid(leaked))
})

test_that("foreign keys are enforced", {
  with_database(file.path(local_dir(), "x.sqlite"), create = TRUE, function(con) {
    DBI::dbExecute(con, "CREATE TABLE parent (id INTEGER PRIMARY KEY)")
    DBI::dbExecute(con, "CREATE TABLE child (parent_id INTEGER REFERENCES parent (id))")
    expect_error(DBI::dbExecute(con, "INSERT INTO child VALUES (1)"), "FOREIGN KEY")
  })
})

test_that("transactions commit on success and roll back on error", {
  with_database(file.path(local_dir(), "x.sqlite"), create = TRUE, function(con) {
    DBI::dbExecute(con, "CREATE TABLE t (x INTEGER)")
    with_transaction(con, function() DBI::dbExecute(con, "INSERT INTO t VALUES (1)"))
    expect_error(with_transaction(con, function() {
      DBI::dbExecute(con, "INSERT INTO t VALUES (2)")
      stop("boom")
    }), "boom")
    expect_equal(DBI::dbGetQuery(con, "SELECT x FROM t")$x, 1)
  })
})

test_that("a second writer waits for the lock instead of failing at once", {
  path <- file.path(local_dir(), "x.sqlite")
  with_database(path, create = TRUE, function(first) {
    with_database(path, function(second) {
      RSQLite::sqliteSetBusyHandler(second, 300L)
      with_transaction(first, function() {
        waited <- system.time(
          expect_error(with_transaction(second, function() NULL), "locked")
        )[["elapsed"]]
        expect_gte(waited, 0.2)
      })
    })
  })
})
