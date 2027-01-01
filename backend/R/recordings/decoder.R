# Runs the decoder, which reads one untrusted file in a process of its own. The process
# can read that file and its own code. It cannot write, start programs or reach the
# network: the operating system sees to that (isolation.R), and Node itself once more
# (backend/decoder/guard.mjs).

# The approved ceiling. It is kept in two ways. Node's own limit on its heap stops the
# process at once. What lies outside the heap is bounded by the sizes that the decoder
# accepts: about 50 MiB for Node, 50 for the archive and 64 for unpacking one entry. This
# process also watches the actual total and ends the decoder above the ceiling.
DECODER_MEMORY_MIB <- 512
DECODER_HEAP_MIB <- 256
DECODER_MAX_OUTPUT_BYTES <- 1024^2
# With a policy, the output is the approved fields themselves.
DECODER_MAX_RECORDING_BYTES <- 32 * 1024^2
DECODER_POLL_MS <- 20

# Returns list(error, seconds, peak_memory_mib, report). `error` is NULL or one of:
# decoder_unavailable, isolation_unavailable, decoder_failed, memory_limit, output_limit, timeout.
# With `policy`, the file of a storage policy, the report holds the approved fields instead of a
# description.
run_decoder <- function(file, timeout_seconds, root = "decoder", script = "main.mjs",
                        heap_mib = DECODER_HEAP_MIB, memory_mib = DECODER_MEMORY_MIB,
                        policy = NULL) {
  if (!decoder_available(root)) {
    return(list(error = "decoder_unavailable"))
  }
  if (!isolation_works(root)) {
    return(list(error = "isolation_unavailable"))
  }
  root <- normalizePath(root)
  files <- normalizePath(c(file, policy))
  max_output <- if (is.null(policy)) DECODER_MAX_OUTPUT_BYTES else DECODER_MAX_RECORDING_BYTES
  node <- normalizePath(Sys.which("node")[[1]])
  started <- proc.time()[["elapsed"]]
  elapsed <- function() proc.time()[["elapsed"]] - started
  # The shell only makes sure that a crash cannot write the memory to a file.
  process <- processx::process$new(
    "/bin/sh",
    c(
      "-c", 'ulimit -c 0; exec "$0" "$@"', isolation_command(node, c(root, files)), node,
      sprintf("--max-old-space-size=%d", as.integer(heap_mib)), "--max-semi-space-size=16",
      "--disallow-code-generation-from-strings", "--permission",
      paste0("--allow-fs-read=", c(paste0(root, "/"), files)),
      "--import", paste0("file://", utils::URLencode(file.path(root, "guard.mjs"))),
      file.path(root, script), files
    ),
    # Nothing is inherited, so neither settings nor NODE_OPTIONS reach the process.
    env = DECODER_ENVIRONMENT, wd = dirname(files[1]),
    # Error output could quote the file. It is discarded.
    stdout = "|", stderr = NULL, stdin = NULL,
    # Ends the decoder even if this process is killed.
    supervise = TRUE, cleanup = TRUE
  )
  on.exit(process$kill())

  output <- character()
  size <- 0
  peak <- 0
  error <- NULL
  repeat {
    process$poll_io(DECODER_POLL_MS)
    chunk <- process$read_output()
    output <- c(output, chunk)
    size <- size + nchar(chunk, "bytes")
    peak <- max(peak, process_memory_mib(process))
    if (size > max_output) error <- "output_limit"
    if (peak > memory_mib) error <- "memory_limit"
    if (elapsed() > timeout_seconds) error <- "timeout"
    if (!is.null(error) || (!process$is_alive() && !process$is_incomplete_output())) break
  }
  result <- list(error = error, seconds = round(elapsed(), 2), peak_memory_mib = ceiling(peak))
  if (!is.null(error)) {
    return(result)
  }
  status <- process$get_exit_status()
  if (!identical(status, 0L)) {
    # Node aborts itself when its heap is full.
    result$error <- if (status %in% c(-6L, 134L)) "memory_limit" else "decoder_failed"
    return(result)
  }
  report <- tryCatch(
    jsonlite::parse_json(paste(output, collapse = ""), simplifyVector = !is.null(policy)),
    error = function(e) NULL
  )
  if (is.null(report)) {
    result$error <- "decoder_failed"
    return(result)
  }
  result$peak_memory_mib <- max(result$peak_memory_mib, report$peak_memory_mib)
  report$peak_memory_mib <- NULL
  result$report <- report
  result
}

# With its children, because on Linux the decoder is a child of the program that isolates it. Zero
# once the process has ended.
process_memory_mib <- function(process) {
  memory <- function(handle) {
    tryCatch(ps::ps_memory_info(handle)[["rss"]] / 1024^2, error = function(e) 0)
  }
  tryCatch(
    {
      handle <- process$as_ps_handle()
      sum(vapply(c(list(handle), ps::ps_children(handle, recursive = TRUE)), memory, 0))
    },
    error = function(e) 0
  )
}

# Before anything is downloaded: can a file be decoded here at all?
decoder_usable <- function(root = "decoder") decoder_available(root) && isolation_works(root)

decoder_available <- function(root = "decoder") {
  node <- Sys.which("node")[[1]]
  if (!nzchar(node) || !file.exists(file.path(root, "node_modules", "fit-file-parser"))) {
    return(FALSE)
  }
  version <- tryCatch(
    processx::run(node, "--version", timeout = 10)$stdout,
    error = function(e) ""
  )
  as.integer(sub("^v([0-9]+)\\..*", "\\1", trimws(version))) %in% 24:99
}
