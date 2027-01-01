repo_root <- dirname(backend_root)

# Two throwaway identities, made once in each test process. They protect nothing.
test_identities <- new.env()
identities <- function() {
  if (is.null(test_identities$dir)) {
    dir <- tempfile("superset-identities-")
    dir.create(dir, mode = "0700")
    dir <- normalizePath(dir)
    for (name in c("one", "two", "other")) {
      file <- file.path(dir, name)
      processx::run(age_program("age-keygen"), c("-o", file))
      Sys.chmod(file, "600")
    }
    test_identities$keys <- vapply(c("one", "two", "other"), function(name) {
      trimws(processx::run(age_program("age-keygen"), c("-y", file.path(dir, name)))$stdout)
    }, "")
    test_identities$dir <- dir
  }
  list(
    one = file.path(test_identities$dir, "one"), two = file.path(test_identities$dir, "two"),
    other = file.path(test_identities$dir, "other"), keys = test_identities$keys
  )
}

# A store with a place for backups, set up as the owner would.
local_vault <- function(env = parent.frame(), ...) {
  store <- local_store(env, ...)
  store$config <- test_config(dirname(store$path))
  store$backup <- list(
    dir = normalizePath(local_dir(env)), recipients = unname(identities()$keys[1:2]),
    problem = NULL
  )
  set_up_destination(store$con, store$config, store$backup, repo_root)
  store
}
back_up <- function(store, ...) {
  create_backup(store$con, store$config, store$backup, repo_root, ...)
}
deletion_items <- function(...) {
  parts <- strsplit(c(...), " ")
  data.frame(
    domain = vapply(parts, `[`, "", 1), identity_key = vapply(parts, `[`, "", 2)
  )
}
delete_now <- function(store, items) {
  delete_items(
    store$con, store$config, store$backup, repo_root, store$rules, items,
    preview_deletion(store$con, items)$confirmation
  )
}
expect_maintenance_error <- function(code, expr) {
  testthat::expect_error(expr, class = paste0("maintenance_", code))
}

# The same store with a connection to the file that has the name now.
reopened <- function(store, env = parent.frame()) {
  store$con <- open_database(store$path)
  do.call(on.exit, list(bquote(DBI::dbDisconnect(.(store$con))), add = TRUE, after = FALSE),
          envir = env)
  store
}
