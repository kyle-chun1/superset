# Who may read more than whether the application works. At every start the backend makes a random
# key. It is known to whoever can read the files of the owner: it is in a page beside the database
# that only the owner can open, and that page exchanges it for a cookie in the owner's browser.
#
# This keeps out other accounts of this computer and programs that can only reach the network. It
# does not keep out a program that runs as the owner. That one can read the page, and the database
# itself. A browser sends the cookie to every port of this address. See docs/api.md.

SESSION_COOKIE <- "superset_session"

# Both are random and live as long as this process. The cookie is not the key, so a cookie that
# leaks cannot be used to make another session.
new_access <- function() {
  secret <- function() paste(openssl::rand_bytes(32), collapse = "")
  list(key = secret(), session = secret(), compare = openssl::rand_bytes(32))
}

# The time this takes says nothing about how much of a wrong value is right.
same_secret <- function(access, given, expected) {
  hash <- function(text) as.character(openssl::sha256(charToRaw(text), key = access$compare))
  is.character(given) && length(given) == 1 && !is.na(given) && nchar(given, "bytes") == 64 &&
    identical(hash(given), hash(expected))
}

# A program sends the key itself, a browser its cookie. Two of anything are refused.
is_signed_in <- function(req, access) {
  header <- req$HTTP_AUTHORIZATION
  if (!is.null(header)) {
    return(is_text(header) && startsWith(header, "Bearer ") &&
             same_secret(access, substring(header, 8), access$key))
  }
  cookies <- req$HTTP_COOKIE
  if (!is_text(cookies)) {
    return(FALSE)
  }
  parts <- trimws(strsplit(cookies, ";", fixed = TRUE, useBytes = TRUE)[[1]])
  ours <- parts[startsWith(parts, paste0(SESSION_COOKIE, "="))]
  length(ours) == 1 &&
    same_secret(access, substring(ours, nchar(SESSION_COOKIE) + 2), access$session)
}
is_text <- function(x) is.character(x) && length(x) == 1 && !is.na(x) && validUTF8(x)

# Everything else is closed, also what does not exist and what is added later without a thought.
OPEN_ROUTES <- c("/api/v1/health", "/api/v1/session")

session_filter <- function(access) {
  function(req, res) {
    if (req$PATH_INFO %in% OPEN_ROUTES || is_signed_in(req, access)) {
      return(plumber::forward())
    }
    handle_signed_out(res)
  }
}

handle_signed_out <- function(res) {
  res$status <- 401L
  res$setHeader("WWW-Authenticate", "Bearer")
  error_body("signed_out", "Sign in on this computer first. Run: make open")
}

# The form of the owner's page. The key is in the body, so it is in no address and no log.
session_handler <- function(access) {
  function(req, res) {
    body <- req$bodyRaw
    given <- if (is.raw(body) && length(body) == 68) rawToChar(body[body != 0])
    if (is.null(given) || !startsWith(given, "key=") ||
          !same_secret(access, substring(given, 5), access$key)) {
      return(handle_signed_out(res))
    }
    res$setHeader("Set-Cookie", paste0(
      SESSION_COOKIE, "=", access$session, "; Path=/api; HttpOnly; SameSite=Strict"
    ))
    res$setHeader("Location", "/")
    res$status <- 303L
    NULL
  }
}

# ---- The owner's page ------------------------------------------------------------------

sign_in_file <- function(path) paste0(path, ".sign-in.html")

# Another backend that is running already keeps its page: this one will not get the port.
write_sign_in <- function(path, access, config) {
  if (port_answers(config$host, config$port)) {
    return(invisible(FALSE))
  }
  old <- Sys.umask("077")
  on.exit(Sys.umask(old))
  file <- sign_in_file(path)
  partial <- paste0(file, ".partial")
  unlink(partial)
  writeLines(sprintf('<!doctype html>
<meta charset="utf-8">
<meta name="referrer" content="no-referrer">
<title>superset</title>
<form method="post" action="http://127.0.0.1:%d/api/v1/session">
<input type="hidden" name="key" value="%s">
<button>Open superset</button>
</form>
<script>document.forms[0].submit()</script>', config$frontend_port, access$key), partial)
  if (!file.rename(partial, file)) stop("The sign-in page cannot be written")
  invisible(TRUE)
}

# Only the page of this process.
remove_sign_in <- function(path, access) {
  file <- sign_in_file(path)
  if (is_plain_file(file) && any(grepl(access$key, readLines(file), fixed = TRUE))) unlink(file)
}

# For the owner. `browse` gets the path, never the key.
# A backend that was killed leaves its page behind.
open_sign_in <- function(config, browse = utils::browseURL) {
  file <- sign_in_file(config$db_path)
  if (!port_answers(config$host, config$port) || !is_plain_file(file) ||
        !is.null(private_file_problem(file, "..", 4096))) {
    config_error("The application is not running. Start it with: make dev")
  }
  browse(paste0("file://", utils::URLencode(file)))
}

port_answers <- function(host, port) {
  tryCatch(
    {
      close(suppressWarnings(
        socketConnection(host, port, blocking = TRUE, open = "r+", timeout = 1)
      ))
      TRUE
    },
    error = function(e) FALSE
  )
}
