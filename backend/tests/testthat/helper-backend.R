# Tests and the processes they start must not inherit settings from the shell, where
# the owner may have turned the real Garmin integration on.
Sys.unsetenv(grep("^SUPERSET_", names(Sys.getenv()), value = TRUE))

backend_root <- normalizePath(testthat::test_path("..", ".."))
sys.source(file.path(backend_root, "R", "load.R"), envir = globalenv())
load_backend(backend_root)

migrations_dir <- file.path(backend_root, "migrations")

# Every test gets its own directory under tempdir(), removed when it ends.
local_dir <- function(env = parent.frame()) {
  dir <- tempfile("superset-test-")
  dir.create(dir)
  do.call(on.exit, list(bquote(unlink(.(dir), recursive = TRUE)), add = TRUE), envir = env)
  normalizePath(dir)
}

test_config <- function(dir, environment = "test") {
  list(
    environment = environment, host = "127.0.0.1", port = 8000L,
    db_path = file.path(dir, "test.sqlite")
  )
}

write_migration <- function(dir, name, ...) {
  writeLines(paste(c(...), collapse = "\n--> statement\n"), file.path(dir, name))
}

table_names <- function(con) sort(DBI::dbListTables(con))

# Send a request through the full plumber pipeline without opening a port.
# A request of the owner, unless `signed_in` is FALSE. The handlers have to be built with OWNER.
OWNER <- new_access()
send_request <- function(api, method, path, host = "127.0.0.1:8000", ..., signed_in = TRUE,
                         body = raw()) {
  request <- new.env()
  request$REQUEST_METHOD <- method
  request$PATH_INFO <- path
  request$QUERY_STRING <- ""
  request$HTTP_HOST <- host
  if (signed_in) request$HTTP_AUTHORIZATION <- paste("Bearer", OWNER$key)
  for (header in names(list(...))) request[[header]] <- list(...)[[header]]
  request$rook.input <- list(
    read = function(...) body, rewind = function() NULL, read_lines = function() character()
  )
  response <- api$call(request)
  response$json <- jsonlite::fromJSON(response$body)
  response
}

# Check a JSON value, with everything inside it, against a schema in the OpenAPI document.
expect_conforms <- function(value, schema, contract, where = "body") {
  if (!is.null(schema[["$ref"]])) schema <- contract$components$schemas[[basename(
    schema[["$ref"]]
  )]]
  if (!is.null(schema$oneOf)) {
    if (is.null(value)) {
      return(
        testthat::expect_true("null" %in% unlist(lapply(schema$oneOf, `[[`, "type")), info = where)
      )
    }
    return(expect_conforms(value, schema$oneOf[[1]], contract, where))
  }
  types <- unlist(schema$type)
  if (is.null(value)) {
    return(testthat::expect_true("null" %in% types, info = where))
  }
  if ("object" %in% types) {
    testthat::expect_setequal(names(value), names(schema$properties))
    testthat::expect_setequal(unlist(schema$required), names(schema$properties))
    for (name in names(value)) {
      expect_conforms(value[[name]], schema$properties[[name]], contract, paste0(where, ".", name))
    }
  } else if ("array" %in% types) {
    testthat::expect_null(names(value), info = where)
    for (item in value) expect_conforms(item, schema$items, contract, paste0(where, "[]"))
  } else {
    right <- (is.character(value) && "string" %in% types) ||
      (is.logical(value) && "boolean" %in% types) ||
      (is.numeric(value) && value == round(value) && value >= 0 && "integer" %in% types)
    testthat::expect_true(right && length(value) == 1, info = where)
    if (!is.null(schema$enum)) testthat::expect_true(value %in% schema$enum, info = where)
    pattern <- list(
      date = "^\\d{4}-\\d{2}-\\d{2}$", `date-time` = "^\\d{4}-\\d{2}-\\d{2}T[0-9:]{8}Z$"
    )
    if (!is.null(schema$format)) testthat::expect_match(value, pattern[[schema$format]])
  }
}
