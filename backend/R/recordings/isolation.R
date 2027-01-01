# The operating system's own limits around the decoder, which reads files from outside. Node's
# permission flags stay as a second wall. They are part of the same program that reads the file,
# so they alone are not enough.
#
# - macOS: sandbox-exec. Everything is denied but reading the program, its libraries and the
#   given files. Apple calls the command deprecated, and its own programs still rely on it.
# - Linux: bwrap (bubblewrap). The process sees a file system with nothing else in it, and has no
#   network. There is no other program in it that could be started.
#
# The memory ceiling is not part of this: see DECODER_MEMORY_MIB. Where neither works, no file is
# decoded. There is no setting that turns this off.

isolation_cache <- new.env(parent = emptyenv())

# All that the process is told. Node would otherwise stop, because it may not read the OpenSSL
# settings of the computer. The decoder needs no cryptography.
DECODER_ENVIRONMENT <- c(LANG = "C", OPENSSL_CONF = "/dev/null")

# The words to put before the command of the decoder, or NULL. `reads` are the files and folders
# it may read.
isolation_command <- function(node, reads, system = Sys.info()[["sysname"]]) {
  node <- normalizePath(node)
  if (system == "Darwin") {
    program <- "/usr/bin/sandbox-exec"
    if (file.exists(program)) c(program, "-p", sandbox_profile(node, reads))
  } else if (system == "Linux") {
    program <- Sys.which("bwrap")[[1]]
    if (nzchar(program)) c(program, bubblewrap_arguments(node, reads))
  }
}

# Where the libraries of Node are, besides those of the system. Only Homebrew has any. Every other
# Node is a single program, and the folders around it can hold anything: ~/bin/node is in the home
# folder.
node_folders <- function(node) {
  brew <- c("/opt/homebrew", "/usr/local")
  brew <- brew[startsWith(node, paste0(brew, "/Cellar/"))]
  if (length(brew) == 1) file.path(brew, c("Cellar", "opt", "lib")) else character()
}

sandbox_profile <- function(node, reads) {
  # A path with these characters could end the text and add a rule.
  if (any(grepl('["\\\\\n]', c(node, reads)))) ingest_abort("invalid_argument")
  rule <- function(kind, paths) sprintf('(%s "%s")', kind, paths)
  folders <- dir.exists(reads)
  parents <- unique(unlist(lapply(c(node_folders(node), node, reads), folders_above)))
  paste(c(
    "(version 1)", "(deny default)",
    # Not part of the default. Without it, native code could read the settings of other programs.
    "(deny process-info*)",
    paste("(allow process-exec", rule("literal", node), ")"),
    # What kind of computer it is.
    "(allow sysctl-read", "(sysctl-name-prefix \"hw.\")", rule("sysctl-name", c(
      "kern.osrelease", "kern.osproductversion", "kern.ostype", "kern.version", "kern.hostname"
    )), ")",
    "(allow file-read*",
    rule("subpath", c("/usr/lib", "/System/Library", "/System/Volumes/Preboot/Cryptexes",
                      node_folders(node), reads[folders])),
    rule("literal", c("/", "/dev/null", "/dev/urandom", "/dev/random", node, reads[!folders])), ")",
    # The names of the folders on the way, not what is in them.
    "(allow file-read-metadata", rule("literal", c(parents, "/var", "/tmp", "/etc")), ")"
  ), collapse = "\n")
}

folders_above <- function(path) {
  above <- character()
  while (path != "/") {
    path <- dirname(path)
    above <- c(above, path)
  }
  above
}

bubblewrap_arguments <- function(node, reads) {
  bind <- function(kind, paths) as.vector(rbind(kind, paths, paths))
  libraries <- c("/lib", "/lib64", "/usr/lib", "/usr/lib64")
  c(
    "--unshare-all", "--die-with-parent", "--new-session", "--cap-drop", "ALL",
    bind("--ro-bind-try", libraries),
    # Only the program itself, not what is beside it.
    bind("--ro-bind", c(node, reads)), "--dev", "/dev",
    # The folders above these files are in memory and could be written to without this.
    "--remount-ro", "/dev", "--remount-ro", "/", "--chdir", "/"
  )
}

# Is the decoder really held back on this computer? Tried once in each process.
isolation_works <- function(root = "decoder") {
  key <- normalizePath(root)
  if (is.null(isolation_cache[[key]])) {
    isolation_cache[[key]] <- tryCatch(probe_isolation(key), error = function(e) FALSE)
  }
  isolation_cache[[key]]
}

probe_isolation <- function(root) {
  folder <- tempfile("isolation-")
  dir.create(folder, mode = "0700")
  on.exit(unlink(folder, recursive = TRUE))
  folder <- normalizePath(folder)
  input <- file.path(folder, "input")
  secret <- file.path(folder, "secret")
  cat("INPUT", file = input)
  cat("SYNTHETIC", file = secret)
  # Something to connect to. It answers nothing and nobody else knows it.
  port <- NULL
  for (attempt in 1:5) {
    candidate <- 20000L + as.integer(openssl::rand_num() * 20000)
    listener <- tryCatch(
      suppressWarnings(serverSocket(candidate)), error = function(e) NULL
    )
    if (!is.null(listener)) {
      port <- candidate
      break
    }
  }
  if (is.null(port)) {
    return(FALSE)
  }
  on.exit(close(listener), add = TRUE)
  node <- Sys.which("node")[[1]]
  before <- isolation_command(node, c(root, input))
  if (is.null(before)) {
    return(FALSE)
  }
  result <- processx::run(
    before[1], c(before[-1], normalizePath(node), file.path(root, "probe.mjs"), input, secret,
                 file.path(folder, "target"), port),
    env = DECODER_ENVIRONMENT, error_on_status = FALSE, timeout = 20
  )
  found <- jsonlite::fromJSON(result$stdout)
  isTRUE(found$readable) && length(found$possible) == 0 &&
    !file.exists(file.path(folder, "target"))
}
