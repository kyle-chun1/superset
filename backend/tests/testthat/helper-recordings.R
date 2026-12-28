# Synthetic original files, built by backend/decoder/tests/fixtures.mjs.
recording_files <- local({
  dir <- NULL
  function(name) {
    if (is.null(dir)) {
      dir <<- tempfile("superset-recordings-") # nolint: assignment_linter.
      processx::run("node", c(file.path(backend_root, "decoder/tests/fixtures.mjs"), dir))
    }
    file.path(dir, name)
  }
})

recording_answer <- function(name, type = "application/x-zip-compressed") {
  function(request) {
    path <- recording_files(name)
    request$sink$write(readBin(path, "raw", file.size(path)))
    request$sink$close(TRUE)
    list(status = 200L, headers = list("content-type" = type), body = raw())
  }
}

workspaces_in <- function(base) {
  list.files(base, pattern = "^superset-original-", full.names = TRUE)
}

# A temporary folder of its own, with the permissions of the system's.
local_base <- function(env = parent.frame()) {
  dir <- local_dir(env)
  Sys.chmod(dir, "0700", use_umask = FALSE)
  dir
}

decoder_root <- file.path(backend_root, "decoder")
