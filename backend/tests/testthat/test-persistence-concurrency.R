# Real processes on a real file, because an in-memory database has no WAL file.
in_background <- function(path, work, ..., env = parent.frame()) {
  ready <- file.path(local_dir(env), "ready")
  process <- callr::r_bg(
    function(root, path, ready, work, ...) {
      source(file.path(root, "R", "load.R"))
      load_backend(root)
      environment(work) <- globalenv()
      with_database(path, function(con) work(con, function() file.create(ready), ...))
    },
    list(backend_root, path, ready, work, ...), env = c(SUPERSET_ENV = "test"), supervise = TRUE
  )
  do.call(on.exit, list(bquote(.(process$kill)()), add = TRUE), envir = env)
  for (i in 1:200) {
    if (file.exists(ready) || !process$is_alive()) break
    Sys.sleep(0.05)
  }
  stopifnot(file.exists(ready))
  process
}
runs <- function(...) json_list(list_activity(...))

test_that("a process killed while saving leaves nothing of its page", {
  store <- local_store()
  ingest(store, "activity_list", runs("1"))
  batch <- start_batch(store$con, store$source_id, "activity_list")
  ingest_page(store$con, store$rules, batch, runs("2"), at(1))
  writer <- in_background(store$path, function(con, ready, rules, batch, page) {
    # Stop after the last row is written and before COMMIT.
    ingest_transaction <- function(con, fn) {
      with_transaction(con, function() {
        fn()
        ready()
        Sys.sleep(60)
      })
    }
    assign("ingest_transaction", ingest_transaction, envir = globalenv())
    ingest_page(con, rules, batch, page, "2030-02-01T12:02:00Z")
  }, store$rules, batch, json_list(list_activity("2", distance = "9"), list_activity("3")))

  # Readers go on and see only what was committed.
  expect_equal(count_rows(store, "raw_record_revisions"), 2)
  # A second writer waits, and is told that nothing was saved.
  RSQLite::sqliteSetBusyHandler(store$con, 50L)
  expect_error(
    ingest_page(store$con, store$rules, batch, runs("4"), at(3)), class = "ingest_database_busy"
  )
  RSQLite::sqliteSetBusyHandler(store$con, BUSY_TIMEOUT_MS)
  writer$kill()

  # A new process finds the committed page, the open batch, and nothing else.
  with_database(store$path, function(con) {
    expect_equal(db_query(con, "SELECT count(*) AS n FROM raw_record_revisions")$n, 2)
    expect_equal(interrupt_batches(con), 1)
  })
  found <- sql(store, "SELECT state, pages_committed AS pages, revisions_added AS added
    FROM meta_ingestion_batches WHERE batch_id = %d", batch)
  expect_equal(found, data.frame(state = "interrupted", pages = 1L, added = 1L))
  expect_sound_raw_layer(store)
  # A new batch repeats the lost page without duplicates.
  counts <- ingest(store, "activity_list", json_list(list_activity("2"), list_activity("3")), 5)
  expect_equal(c(counts$records_unchanged, counts$revisions_added), c(1, 1))
  expect_sound_raw_layer(store)
})

test_that("a writer waits for another process and then succeeds", {
  store <- local_store()
  in_background(store$path, function(con, ready) {
    with_transaction(con, function() {
      ready()
      Sys.sleep(1)
    })
  })
  RSQLite::sqliteSetBusyHandler(store$con, 600L)
  expect_equal(ingest(store, "activity_list", runs("1"))$revisions_added, 1)
})

test_that("two processes saving the same records make no duplicates", {
  store <- local_store()
  page <- json_list(vapply(as.character(1:20), list_activity, ""))
  batch <- start_batch(store$con, store$source_id, "activity_list")
  other <- in_background(store$path, function(con, ready, rules, batch, page) {
    ready()
    for (minute in 11:15) {
      ingest_page(con, rules, batch, page, sprintf("2030-02-01T12:%d:00Z", minute))
    }
  }, store$rules, batch, page)
  for (minute in 21:25) ingest_page(store$con, store$rules, batch, page, at(minute))
  other$wait(20000)
  expect_equal(other$get_exit_status(), 0)
  finish_batch(store$con, batch, "complete")
  expect_equal(count_rows(store, "raw_records"), 20)
  expect_equal(count_rows(store, "raw_record_revisions"), 20)
  expect_equal(sql(store, "SELECT pages_committed AS n FROM meta_ingestion_batches")$n, 10)
  expect_sound_raw_layer(store)
})

test_that("a second batch is refused in another process too", {
  store <- local_store()
  start_batch(store$con, store$source_id, "weight")
  refused <- in_background(store$path, function(con, ready, source_id) {
    ready()
    tryCatch(start_batch(con, source_id, "weight"), ingest_error = function(e) e$code)
  }, store$source_id)
  refused$wait(20000)
  expect_equal(refused$get_result(), "batch_already_running")
})

test_that("an error in the middle of a page rolls everything back", {
  store <- local_store()
  batch <- start_batch(store$con, store$source_id, "activity_list")
  run_sql(store, "CREATE TRIGGER stop_here BEFORE INSERT ON raw_validations
    WHEN new.raw_revision_id = 2 BEGIN SELECT raise(ABORT, 'x'); END")
  page <- json_list(list_activity("1"), list_activity("2"))
  expect_error(
    ingest_page(store$con, store$rules, batch, page, at(0)), class = "ingest_database_failure"
  )
  for (table in grep("^raw_|pipeline", table_names(store$con), value = TRUE)) {
    expect_equal(count_rows(store, table), 0, info = table)
  }
  run_sql(store, "DROP TRIGGER stop_here")
  expect_equal(ingest_page(store$con, store$rules, batch, page, at(1))$revisions_added, 2)
})
