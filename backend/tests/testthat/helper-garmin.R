# Fail closed: from here on, every httr2 request in the test process is an error
# unless a test replaces this hook to reach a server on the loopback interface.
options(httr2_mock = function(req) stop("Outgoing requests are blocked in tests"))

FAKE_KEY <- "SYNTHETIC-KEY-not-a-credential"
START <- as.POSIXct("2030-01-05 00:00:00", tz = "UTC")

fixture <- function(name) {
  path <- testthat::test_path("fixtures", "garmin", paste0(name, ".json"))
  paste(readLines(path), collapse = "\n")
}

respond <- function(body = "", status = 200L, type = "application/json", ...) {
  list(
    status = as.integer(status), headers = list("content-type" = type, ...), body = charToRaw(body)
  )
}

# A token shaped like Garmin's. `exp` is in seconds after `issued`.
fake_token <- function(label = "one", exp = 86400, issued = START) {
  claims <- if (is.null(exp)) {
    "{}"
  } else {
    sprintf('{"exp":%.0f}', as.numeric(issued) + exp)
  }
  encoded <- gsub("=", "", jsonlite::base64_enc(charToRaw(claims)))
  paste0("SYNTHETIC-", label, ".", chartr("+/", "-_", encoded), ".fake")
}

# A clock that moves only when a test or a simulated wait moves it.
fake_time <- function() {
  time <- new.env()
  time$now <- START
  time$waits <- numeric()
  time$clock <- function() time$now
  time$sleep <- function(seconds) {
    time$waits <- c(time$waits, seconds)
    time$now <- time$now + seconds
  }
  time
}

# Stands in for the network only. Everything above garmin_send() is real. Token
# requests are answered separately. Data requests go through `answers` in order:
# each is a response, an error to signal, or a function of the request.
fake_garmin <- function(answers = list(), tokens = NULL) {
  server <- new.env()
  server$requests <- list()
  server$exchanges <- 0L
  server$send <- function(request) {
    if (request$path == GARMIN_TOKEN_PATH) {
      server$exchanges <- server$exchanges + 1L
      answer <- if (is.null(tokens)) {
        respond(fake_token(server$exchanges), type = "text/plain")
      } else {
        tokens[[min(server$exchanges, length(tokens))]]
      }
    } else {
      server$requests <- c(server$requests, list(request))
      index <- length(server$requests)
      if (index > length(answers)) stop("Unexpected request number ", index)
      answer <- answers[[index]]
    }
    if (is.function(answer)) answer <- answer(request)
    if (inherits(answer, "condition")) stop(answer)
    answer
  }
  server
}

local_key_file <- function(key = FAKE_KEY, mode = "0600", env = parent.frame()) {
  path <- file.path(local_dir(env), "garmin-key")
  writeLines(key, path)
  Sys.chmod(path, mode, use_umask = FALSE)
  path
}

garmin_settings <- function(key_file, ...) {
  utils::modifyList(
    list(environment = "test", enabled = TRUE, key_file = key_file, timeout_seconds = 30L),
    list(...)
  )
}

test_client <- function(server, time = fake_time(), key_file = local_key_file(env = env),
                        env = parent.frame()) {
  garmin_client(
    garmin_settings(key_file), dirname(backend_root), send = server$send, clock = time$clock,
    sleep = time$sleep, jitter = function(n) 1
  )
}

expect_garmin_error <- function(object, category) {
  testthat::expect_error(object, class = paste0("garmin_", category))
}
