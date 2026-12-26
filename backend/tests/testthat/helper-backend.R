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
send_request <- function(api, method, path) {
  request <- new.env()
  request$REQUEST_METHOD <- method
  request$PATH_INFO <- path
  request$QUERY_STRING <- ""
  request$HTTP_HOST <- "127.0.0.1"
  request$rook.input <- list(
    read = function(...) raw(), rewind = function() NULL, read_lines = function() character()
  )
  response <- api$call(request)
  response$json <- jsonlite::fromJSON(response$body)
  response
}
