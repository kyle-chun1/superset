# Builders for invented records. Nothing here comes from a real account.

definitions_dir <- file.path(backend_root, "definitions")

# A list of dotted paths and values as JSON text. Values are written as given, so a
# test controls the exact text of every number.
json_object <- function(...) {
  fields <- list(...)
  if (length(fields) == 0) {
    return("{}")
  }
  heads <- sub("[.].*$", "", names(fields))
  members <- vapply(unique(heads), function(head) {
    own <- fields[heads == head]
    nested <- grepl(".", names(own), fixed = TRUE)
    names(own) <- sub("^[^.]*[.]", "", names(own))
    value <- if (any(nested)) do.call(json_object, own) else own[[1]]
    sprintf('"%s":%s', head, value)
  }, "")
  paste0("{", paste(members, collapse = ","), "}")
}
json_list <- function(...) paste0("[", paste(c(...), collapse = ","), "]")
quoted <- function(text) paste0('"', text, '"')

list_activity <- function(id = "9007199254740993", ...) {
  fields <- list(
    activityId = id, startTimeLocal = quoted("2030-01-01 07:00:00"),
    startTimeGMT = quoted("2030-01-01 12:00:00"), activityType.typeKey = quoted("running"),
    distance = "5000.5", duration = "1500.25"
  )
  do.call(json_object, utils::modifyList(fields, list(...)))
}
detail_activity <- function(id = "9007199254740993", ...) {
  fields <- list(
    activityId = id, activityTypeDTO.typeKey = quoted("running"),
    summaryDTO.startTimeLocal = quoted("2030-01-01T07:00:00.0"),
    summaryDTO.startTimeGMT = quoted("2030-01-01T12:00:00.0"),
    summaryDTO.distance = "5000.5", summaryDTO.duration = "1500.25"
  )
  do.call(json_object, utils::modifyList(fields, list(...)))
}
daily_day <- function(date = "2030-01-01", ...) {
  json_object(calendarDate = quoted(date), ...)
}
daily_page <- function(...) sprintf('{"data":%s}', json_list(...))

# A closed, empty database with all migrations, made once in each test process. Nothing opens it
# again: each test gets a copy of its own. The migrations have tests of their own.
empty_database <- new.env()
copy_empty_database <- function(config) {
  if (is.null(empty_database$path)) {
    dir <- tempfile("superset-empty-")
    dir.create(dir)
    empty <- test_config(dir)
    initialize_database(empty, migrations_dir)
    stopifnot(identical(list.files(dir), basename(empty$db_path))) # no WAL is left
    Sys.chmod(empty$db_path, "0400")
    empty_database$path <- empty$db_path
  }
  stopifnot(file.copy(empty_database$path, config$db_path), Sys.chmod(config$db_path, "0600"))
}

# A new database file with the full schema and one source.
local_store <- function(env = parent.frame(), rules = load_rules(definitions_dir)) {
  config <- test_config(local_dir(env))
  copy_empty_database(config)
  con <- open_database(config$db_path)
  # A test that exchanges the file has closed it already.
  do.call(on.exit, list(bquote(if (DBI::dbIsValid(.(con))) DBI::dbDisconnect(.(con))),
                        add = TRUE, after = FALSE), envir = env)
  list(con = con, path = config$db_path, rules = rules, source_id = ensure_source(con, "garmin"))
}

# One batch with one page. Times are minutes after noon, so tests can order them.
at <- function(minute) sprintf("2030-02-01T12:%02d:00Z", minute)
ingest <- function(store, operation, text, minute = 0, rules = store$rules) {
  batch <- start_batch(store$con, store$source_id, operation)
  counts <- ingest_page(store$con, rules, batch, text, at(minute))
  finish_batch(store$con, batch, "complete")
  c(counts, batch_id = batch)
}

sql <- function(store, text, ...) DBI::dbGetQuery(store$con, sprintf(text, ...))
run_sql <- function(store, text, ...) DBI::dbExecute(store$con, sprintf(text, ...))
count_rows <- function(store, table) sql(store, "SELECT count(*) AS n FROM %s", table)$n

suppress <- function(store, domain, identity_key, source_id = store$source_id) {
  id <- "00000000-0000-4000-8000-000000000001"
  run_sql(
    store, "INSERT INTO meta_deletions (deletion_id, cause, requested_at, completed_at)
              VALUES ('%1$s', 'owner_request', '%2$s', '%2$s')
            ON CONFLICT DO NOTHING", id, at(0)
  )
  run_sql(
    store, "INSERT INTO meta_deletion_suppressions VALUES (%d, '%s', '%s', '%s')",
    source_id, domain, identity_key, id
  )
  # As if it had been approved. What was not is in test-maintenance-anchor.R.
  write_anchor(database_file(store$con), directives_state(store$con))
}

# What the schema alone cannot guarantee, checked with plain SQL.
# The counts of a batch stay as they were when some of its records are deleted later.
expect_sound_raw_layer <- function(store, deleted = FALSE) {
  none <- function(query) testthat::expect_equal(nrow(sql(store, query)), 0, info = query)
  testthat::expect_equal(sql(store, "PRAGMA integrity_check")[[1]], "ok")
  none("PRAGMA foreign_key_check")
  # The current revision is the newest one that was read in order.
  none("SELECT * FROM raw_records r WHERE current_revision_id IS NOT (
          SELECT raw_revision_id FROM raw_record_revisions v
          WHERE v.raw_record_id = r.raw_record_id AND arrival = 'in_order'
          ORDER BY revision_number DESC LIMIT 1)")
  none("SELECT raw_record_id FROM raw_record_revisions GROUP BY raw_record_id
        HAVING max(revision_number) <> count(*)")
  none("SELECT * FROM raw_record_revisions WHERE raw_revision_id NOT IN
          (SELECT raw_revision_id FROM raw_retrievals)")
  none("SELECT * FROM raw_record_revisions WHERE raw_revision_id NOT IN
          (SELECT raw_revision_id FROM raw_validations)")
  if (!deleted) none("
    SELECT batch_id FROM meta_ingestion_batches b WHERE revisions_added + records_unchanged <>
          (SELECT count(*) FROM raw_retrievals t WHERE t.batch_id = b.batch_id)")
  stored <- sql(store, "SELECT payload, payload_sha256 FROM raw_record_revisions")
  actual <- vapply(stored$payload, function(p) {
    paste0(openssl::sha256(charToRaw(enc2utf8(p))))
  }, "", USE.NAMES = FALSE)
  testthat::expect_equal(actual, stored$payload_sha256)
}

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

# Protected history, changed by another program: `code` runs without the triggers that would refuse
# it, and they are there again afterwards. Superset has to notice such a change by other means.
unprotected <- function(store, code) {
  triggers <- sql(store, "SELECT name, sql FROM sqlite_schema WHERE type = 'trigger'")
  for (name in triggers$name) run_sql(store, "DROP TRIGGER %s", name)
  on.exit(for (text in triggers$sql) DBI::dbExecute(store$con, text))
  force(code)
}
tamper <- function(store, text, ...) unprotected(store, run_sql(store, text, ...))
