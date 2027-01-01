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
  close <- bquote(if (DBI::dbIsValid(.(store$con))) DBI::dbDisconnect(.(store$con)))
  do.call(on.exit, list(close, add = TRUE, after = FALSE), envir = env)
  store
}

# The functions of the maintenance with the settings of a store filled in.
restore_plan <- function(store, name, identity = identities()$one, ...) {
  prepare_restore(
    store$config, store$backup, repo_root, store$rules, migrations_dir, identity, name, ...
  )
}
activate_now <- function(store, code) {
  force(code)
  # Nobody may have the database open, as in the owner's command.
  if (DBI::dbIsValid(store$con)) DBI::dbDisconnect(store$con)
  activate_restore(store$config, store$backup, repo_root, code)
}
# As the owner has noted it, or as somebody would read it from the disk.
receipt_of <- function(store, generation) {
  file <- ledger_file(store$backup$dir, generation)
  ledger_receipt(list(
    generation = generation,
    sha256 = if (file.exists(file)) file_sha256(file) else strrep("0", 64)
  ))
}
tested_restore <- function(store, name, identity = identities()$one) {
  test_restore(store$con, store$config, store$backup, repo_root, store$rules, migrations_dir,
               identity, name)
}
resume_now <- function(store, rules = store$rules) {
  resume_privacy(store$con, store$config, store$backup, repo_root, rules)
}

# A copy of the definitions with a second storage policy that lacks some fields, as the owner would
# approve it, and with the dictionary that belongs to it. Returns the rules.
rules_without <- function(..., env = parent.frame()) {
  dir <- file.path(local_dir(env), "definitions")
  dir.create(dir)
  file.copy(list.files(definitions_dir, full.names = TRUE), dir, recursive = TRUE)
  new <- file.path(dir, "storage-policy", "2")
  dir.create(new)
  file.copy(file.path(dir, "storage-policy", "1", "garmin"), new, recursive = TRUE)
  for (field in c(...)) {
    parts <- strsplit(field, " ")[[1]]
    file <- file.path(new, "garmin", paste0(parts[1], ".json"))
    policy <- jsonlite::parse_json(paste(readLines(file), collapse = "\n"))
    policy$fields <- lapply(policy$fields, function(group) {
      group$paths[[parts[2]]] <- NULL
      group
    })
    policy$fields <- Filter(function(group) length(group$paths) > 0, policy$fields)
    writeLines(jsonlite::toJSON(policy, auto_unbox = TRUE, pretty = TRUE), file)
  }
  dictionary <- file.path(dir, "dictionary", "2")
  dir.create(dictionary)
  for (file in list.files(file.path(dir, "dictionary", "1"), full.names = TRUE)) {
    content <- jsonlite::parse_json(paste(readLines(file), collapse = "\n"))
    if (!is.null(content$metrics)) {
      content$metrics <- lapply(content$metrics, function(metric) {
        metric$sources <- Filter(function(source) {
          !paste(source$operation, source$path) %in% c(...)
        }, metric$sources)
        metric
      })
      content$metrics <- Filter(function(metric) length(metric$sources) > 0, content$metrics)
    }
    writeLines(
      jsonlite::toJSON(content, auto_unbox = TRUE, pretty = TRUE, digits = NA, null = "null"),
      file.path(dictionary, basename(file))
    )
  }
  load_rules(dir, privacy_policy = "2", dictionary = "2")
}

# Is a text anywhere in the files of the database, or beside it? Also in its WAL file.
left_in_files <- function(store, text) {
  files <- list.files(dirname(store$path), recursive = TRUE, all.files = TRUE, full.names = TRUE)
  basename(files[vapply(files, function(file) {
    length(grepRaw(text, readBin(file, "raw", file.size(file)), fixed = TRUE)) > 0
  }, TRUE)])
}

# Runs `work(store, ...)` in a new process that is really killed at the nth call of a function:
# before it, or after it and before anything else. Returns the exit status, -9 if it was killed.
killed_in <- function(store, work, name, when, nth = 1, ...) {
  process <- callr::r_bg(function(path, backup, work, name, when, nth, more) {
    for (file in list.files(".", "^helper")) source(file)
    calls <- 0
    original <- get(name, globalenv())
    assign(name, function(...) {
      calls <<- calls + 1
      if (when == "before" && calls == nth) tools::pskill(Sys.getpid(), tools::SIGKILL)
      result <- original(...)
      if (when == "after" && calls == nth) tools::pskill(Sys.getpid(), tools::SIGKILL)
      result
    }, globalenv())
    store <- list(
      con = open_database(path), path = path, rules = load_rules(definitions_dir),
      config = test_config(dirname(path)), backup = backup
    )
    environment(work) <- globalenv()
    do.call(work, c(list(store), more))
  }, list(store$path, store$backup, work, name, when, nth, list(...)),
  wd = file.path(backend_root, "tests", "testthat"),
  env = c(callr::rcmd_safe_env(), SUPERSET_ENV = "test", TESTTHAT = "true"))
  withr::defer(process$kill())
  process$wait(60000)
  process$get_exit_status()
}

# For the tests with killed processes.
filled_vault <- function(env = parent.frame()) {
  store <- local_vault(env)
  save_list(store, 0, id = "41", activityName = quoted("DELETEDMARK"))
  save_list(store, 1, id = "42", activityName = quoted("KEPTMARK"))
  normalize(store)
  store
}
left_behind <- function(store) {
  c(list.files(dirname(store$path), "[.]work-", all.files = TRUE),
    list.files(store$backup$dir, "partial", all.files = TRUE))
}

# As if each folder were a disk of its own.
separate_volumes <- function(path) {
  list(id = c(path), disks = c(path), encrypted = TRUE, owners = TRUE)
}
