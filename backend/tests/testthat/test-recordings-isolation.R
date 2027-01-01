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

test_that("what lies beside a Node that is a single program stays hidden", {
  places <- c("/home/me/bin", "/home/me/.local/bin", "/usr/local/bin", "/opt")
  for (node in file.path(places, "node")) {
    profile <- sandbox_profile(node, "/x/input")
    allowed <- regmatches(profile, gregexpr('[(]subpath "[^"]*"', profile))[[1]]
    expect_length(grep("home|local|opt|\"/\"", allowed), 0)
    expect_match(profile, sprintf('(literal "%s")', node), fixed = TRUE)
    words <- bubblewrap_arguments(node, "/x/input")
    shown <- words[which(words == "--ro-bind") + 1]
    expect_setequal(shown, c(node, "/x/input"))
    expect_equal(tail(words, 6), c("--remount-ro", "/dev", "--remount-ro", "/", "--chdir", "/"))
  }
})

test_that("the settings of other programs cannot be read, also not by native code", {
  skip_if_not(Sys.info()[["sysname"]] == "Darwin", "macOS only")
  skip_if_not(nzchar(Sys.which("cc")), "no C compiler")
  folder <- normalizePath(local_dir())
  source <- file.path(folder, "look.c")
  writeLines(c(
    "#include <stdio.h>", "#include <stdlib.h>", "#include <string.h>", "#include <sys/sysctl.h>",
    "int main(int c, char **v) {",
    "  static char b[1 << 20]; size_t n = sizeof b;",
    "  int m[3] = {CTL_KERN, KERN_PROCARGS2, atoi(v[1])};",
    "  if (sysctl(m, 3, b, &n, 0, 0)) { puts(\"refused\"); return 0; }",
    "  for (size_t i = 0; i + 9 < n; i++)",
    "    if (!memcmp(b + i, \"SYNTHETIC\", 9)) { puts(\"read\"); return 0; }",
    "  puts(\"hidden\"); return 0; }"
  ), source)
  program <- file.path(folder, "look")
  processx::run("cc", c(source, "-o", program))
  other <- processx::process$new(
    Sys.which("node")[[1]], c("-e", "setTimeout(() => {}, 30000)"), env = c(X = "SYNTHETIC")
  )
  withr::defer(other$kill())
  Sys.sleep(0.3)
  look <- function(before) {
    words <- c(before, program, other$get_pid())
    trimws(processx::run(words[1], words[-1], error_on_status = FALSE)$stdout)
  }
  expect_equal(look(NULL), "read")
  expect_equal(look(isolation_command(program, folder, "Darwin")), "refused")
})
