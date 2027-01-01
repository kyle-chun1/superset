# The operating system's own limits around the decoder. Node's permission flags are off in the
# probe, so it shows what the system alone prevents.

probe <- function(before) {
  folder <- local_dir()
  input <- file.path(folder, "input")
  secret <- file.path(folder, "secret")
  cat("INPUT", file = input)
  cat("SYNTHETIC", file = secret)
  port <- httpuv::randomPort()
  listener <- serverSocket(port)
  on.exit(close(listener))
  node <- normalizePath(Sys.which("node")[[1]])
  command <- c(before(node, c(normalizePath(decoder_root), input)), node,
               file.path(normalizePath(decoder_root), "probe.mjs"), input, secret,
               file.path(folder, "target"), port)
  result <- processx::run(
    command[1], command[-1], env = c(DECODER_ENVIRONMENT, SUPERSET_X = "1"),
    error_on_status = FALSE, timeout = 20
  )
  jsonlite::fromJSON(result$stdout)
}

test_that("the system refuses files, writing, programs and the network", {
  expect_true(isolation_works(decoder_root))
  found <- probe(isolation_command)
  expect_true(found$readable)
  # The one setting was given on purpose.
  expect_equal(found$possible, "settings")
})

test_that("without the isolation the probe notices everything", {
  found <- probe(function(node, reads) NULL)
  expect_setequal(
    unique(found$possible), c("read", "write", "write_input", "spawn", "settings", "network")
  )
})

test_that("no file is decoded where the system cannot isolate, and no setting changes that", {
  root <- file.path(local_dir(), "decoder")
  dir.create(file.path(root, "node_modules", "fit-file-parser"), recursive = TRUE)
  file.copy(file.path(decoder_root, c("guard.mjs", "probe.mjs")), root)
  writeLines("process.stdout.write('{\"peak_memory_mib\":1}')", file.path(root, "main.mjs"))
  decode <- function() run_decoder(recording_files("ordinary.zip"), 10, root = root)
  forget <- function() rm(list = ls(isolation_cache), envir = isolation_cache)
  withr::defer(forget())
  for (broken in list(
    function(...) NULL, # nothing is installed
    function(node, reads, ...) "/usr/bin/env", # starts the program without any limit
    function(...) "/nonexistent/program"
  )) {
    forget()
    local({
      local_constant("isolation_command", broken)
      expect_equal(decode(), list(error = "isolation_unavailable"))
    })
  }
  forget()
  expect_null(decode()$error)
  expect_null(isolation_command(Sys.which("node")[[1]], root, system = "Windows"))
})

test_that("a path cannot add a rule to the sandbox", {
  node <- Sys.which("node")[[1]]
  for (path in c('/tmp/a") (allow default) ("', "/tmp/a\\", "/tmp/a\n(allow default)")) {
    error <- expect_error(sandbox_profile(node, path), class = "ingest_error")
    expect_equal(error$code, "invalid_argument")
  }
})
