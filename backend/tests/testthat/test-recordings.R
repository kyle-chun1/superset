# The private folder and the decoding process.

decode <- function(name, ...) run_decoder(recording_files(name), 30, root = decoder_root, ...)

# ---- The private folder -----------------------------------------------------------

test_that("a workspace is private, unique and removed completely", {
  base <- local_base()
  old <- Sys.umask("000")
  withr::defer(Sys.umask(old))
  first <- open_workspace(base, dirname(backend_root))
  expect_equal(as.character(file.info(first$path)$mode), "700")
  expect_equal(as.character(file.info(first$file)$mode), "600")
  expect_equal(as.character(Sys.umask()), "0")
  # Only one original file is handled at a time.
  expect_error(open_workspace(base, dirname(backend_root)), "Another run")
  expect_true(first$close())
  second <- open_workspace(base, dirname(backend_root))
  expect_false(first$path == second$path)
  expect_true(second$close())
  expect_length(list.files(base, all.files = TRUE, no.. = TRUE), 0)
})

test_that("unsafe places are refused", {
  base <- local_base()
  root <- dirname(backend_root)
  expect_error(open_workspace(file.path(base, "missing"), root), "no usable")
  expect_error(open_workspace(file.path(backend_root, "tests"), root), "not safe")
  expect_error(open_workspace(base, base), "not safe")
  Sys.chmod(base, "0777", use_umask = FALSE)
  expect_error(open_workspace(base, root), "not safe")
  Sys.chmod(base, "1777", use_umask = FALSE)
  expect_true(open_workspace(base, root)$close())
})

test_that("cleaning removes only leftovers of this application", {
  base <- local_base()
  root <- dirname(backend_root)
  ended <- processx::process$new("true")
  ended$wait()
  leftover <- function(pid, file = "download") {
    path <- file.path(base, sprintf("superset-original-%d-%s", pid, strrep("ab", 8)))
    dir.create(path)
    writeLines("x", file.path(path, file))
    path
  }
  gone <- leftover(ended$get_pid())
  active <- leftover(Sys.getpid())
  unexpected <- file.path(
    base, sprintf("superset-original-%d-%s", ended$get_pid(), strrep("cd", 8))
  )
  dir.create(unexpected)
  writeLines("x", file.path(unexpected, "other"))

  # Names that are close, a link with a matching name, and a link inside a leftover.
  outside <- file.path(base, "outside")
  dir.create(outside)
  writeLines("keep", file.path(outside, "download"))
  for (name in c("superset-original-x", "superset-original-1-short")) {
    dir.create(file.path(base, name))
  }
  link <- file.path(base, sprintf("superset-original-%d-%s", ended$get_pid(), strrep("ef", 8)))
  file.symlink(outside, link)
  unlink(file.path(gone, "download"))
  file.symlink(file.path(outside, "download"), file.path(gone, "download"))

  expect_equal(clean_workspaces(base, root), list(found = 2L, removed = 1L))
  expect_false(dir.exists(gone))
  expect_true(all(dir.exists(c(active, unexpected, link, file.path(base, "superset-original-x")))))
  expect_equal(readLines(file.path(outside, "download")), "keep")
  # An old folder is a leftover even if its process number is in use again.
  Sys.setFileTime(active, Sys.time() - 2 * WORKSPACE_MAX_AGE_SECONDS)
  clean_workspaces(base, root)
  expect_false(dir.exists(active))
})

# ---- The decoding process ---------------------------------------------------------

test_that("the decoder describes a file from a separate process", {
  result <- decode("ordinary.zip")
  expect_null(result$error)
  expect_equal(result$report$format, "zip")
  expect_equal(result$report$recordings[[1]]$samples$count, 6L)
  expect_equal(result$report$recordings[[1]]$laps$count, 2L)
  expect_gt(result$peak_memory_mib, 10)
  expect_lt(result$peak_memory_mib, DECODER_MEMORY_MIB)
})

test_that("refusals and damage are fixed codes", {
  expect_equal(decode("traversal.zip")$report$error, "unsafe_path")
  expect_equal(decode("truncated.zip")$report$recordings[[1]]$error, "fit_truncated")
})

test_that("the heap limit stops a file that needs too much memory", {
  result <- decode("heavy.zip")
  expect_equal(result$error, "memory_limit")
  expect_null(result$report)
  expect_lt(result$peak_memory_mib, DECODER_MEMORY_MIB)
})

# A copy of the decoder with another main program, to misbehave in a known way.
misbehaving <- function(code, env = parent.frame()) {
  root <- file.path(local_dir(env), "decoder")
  dir.create(file.path(root, "node_modules", "fit-file-parser"), recursive = TRUE)
  file.copy(file.path(decoder_root, c("guard.mjs", "probe.mjs")), root)
  writeLines(code, file.path(root, "main.mjs"))
  root
}
run_misbehaving <- function(code, ..., timeout = 10) {
  run_decoder(recording_files("ordinary.zip"), timeout, root = misbehaving(code), ...)
}

test_that("memory outside the heap, time and output are limited", {
  # 200 MiB beside the heap, against a ceiling of 150.
  memory <- run_misbehaving(
    "globalThis.x = Buffer.alloc(200 * 1024 * 1024, 1); setTimeout(() => {}, 9000)",
    memory_mib = 150
  )
  expect_equal(memory$error, "memory_limit")
  expect_lt(memory$seconds, 5)
  time <- run_misbehaving("while (true) {}", timeout = 1)
  expect_equal(time$error, "timeout")
  expect_lt(time$seconds, 3)
  output <- run_misbehaving("process.stdout.write('x'.repeat(3e6))")
  expect_equal(output$error, "output_limit")
})

test_that("a crash or a wrong answer reveals nothing", {
  crash <- run_misbehaving("throw new Error('PRIVATE-MARKER')")
  expect_equal(crash$error, "decoder_failed")
  expect_no_match(paste(unlist(crash), collapse = " "), "PRIVATE")
  expect_equal(run_misbehaving("process.stdout.write('PRIVATE-MARKER')")$error, "decoder_failed")
})

test_that("the process has no network, no other files, no writing and no settings", {
  other <- file.path(local_dir(), "other")
  writeLines("PRIVATE-MARKER", other)
  code <- sprintf("
    import { readFileSync, writeFileSync } from 'node:fs'
    const refused = async (action) => { try { await action(); return false } catch { return true } }
    const result = {
      modules: true, read: await refused(() => readFileSync('%s')),
      write: await refused(() => writeFileSync('%s', 'x')),
      evaluate: await refused(() => eval('1')),
      globals: typeof fetch + typeof WebSocket + typeof process.getBuiltinModule,
      binding: await refused(() => process.binding('tcp_wrap')),
      settings: Object.keys(process.env).filter((n) => /SUPERSET|HOME|NODE/.test(n)).length,
    }
    for (const name of ['net', 'http', 'https', 'http2', 'dgram', 'dns', 'tls', 'module',
      'child_process', 'worker_threads', 'inspector', 'vm']) {
      if (!await refused(() => import('node:' + name)) || !await refused(() => import(name))) {
        result.modules = false
      }
    }
    process.stdout.write(JSON.stringify({ peak_memory_mib: 1, ...result }))", other, other)
  withr::local_envvar(SUPERSET_EXAMPLE = "PRIVATE-MARKER", NODE_OPTIONS = "--no-warnings")
  result <- run_misbehaving(code)
  expect_equal(result$report, list(
    modules = TRUE, read = TRUE, write = TRUE, evaluate = TRUE,
    globals = "undefinedundefinedundefined", binding = TRUE, settings = 0L
  ))
  expect_equal(readLines(other), "PRIVATE-MARKER")
})

test_that("a missing decoder is reported", {
  result <- run_decoder(recording_files("ordinary.zip"), 10, root = local_dir())
  expect_equal(result$error, "decoder_unavailable")
})
