empty_page <- respond("[]")
unauthorized <- respond("", 401)
read_once <- function(client) garmin_list_activities(client, "2030-01-01", "2030-01-02")

exchange_with <- function(answer) {
  time <- fake_time()
  server <- fake_garmin(rep(list(empty_page), 9), tokens = list(answer))
  list(client = test_client(server, time, env = parent.frame()), server = server, time = time)
}

test_that("the token request matches Garmin's documentation", {
  seen <- NULL
  server <- fake_garmin(list(empty_page), tokens = list(function(request) {
    seen <<- request
    respond(paste0(fake_token(), "\n"), type = "text/plain")
  }))
  read_once(test_client(server))
  expect_equal(seen$method, "POST")
  expect_equal(seen$path, "/personalapitoken-service/personal-api/personal-api-key/token")
  expect_equal(seen$authorization, paste("ApiKey", FAKE_KEY))
  expect_equal(seen$query, list())
  expect_equal(server$requests[[1]]$authorization, paste("Bearer", fake_token()))
  expect_equal(server$requests[[1]]$accept, "application/json")
})

test_that("creating a client contacts nobody, and a missing key stops before the network", {
  server <- fake_garmin()
  test_client(server)
  expect_equal(server$exchanges, 0L)
  client <- test_client(server, key_file = file.path(local_dir(), "nothing"))
  expect_garmin_error(read_once(client), "credential_missing")
  expect_equal(server$exchanges, 0L)
})

test_that("responses that are not a token are refused", {
  bad <- list(
    respond("", 200), respond("", 204), respond("  \n"), respond('{"access_token":"x"}'),
    respond('"quoted"'), respond("<html>Sign in</html>", type = "text/html"),
    respond("two tokens"), respond(strrep("a", 20000)),
    list(status = 200L, headers = list(), body = as.raw(c(97, 0, 98)))
  )
  for (answer in bad) {
    setup <- exchange_with(answer)
    expect_garmin_error(read_once(setup$client), "invalid_response")
    expect_length(setup$server$requests, 0)
  }
  expired <- exchange_with(respond(fake_token(exp = -5)))
  expect_garmin_error(read_once(expired$client), "invalid_response")
})

test_that("a token is reused until one hour before its 24 hours end", {
  setup <- exchange_with(respond(fake_token()))
  read_once(setup$client)
  setup$time$now <- START + 23 * 3600 - 1
  read_once(setup$client)
  expect_equal(setup$server$exchanges, 1L)
  setup$time$now <- START + 23 * 3600
  read_once(setup$client)
  expect_equal(setup$server$exchanges, 2L)
})

test_that("the unverified expiry claim can shorten a token's life but not extend it", {
  renewals <- function(token, after) {
    setup <- exchange_with(respond(token))
    read_once(setup$client)
    setup$time$now <- START + after
    read_once(setup$client)
    setup$server$exchanges
  }
  expect_equal(renewals(fake_token(exp = 7200), 6400), 1L)
  expect_equal(renewals(fake_token(exp = 7200), 6500), 2L)
  expect_equal(renewals(fake_token(exp = 10 * 86400), 23 * 3600), 2L)
  # Without a usable claim, the documented 24 hours apply.
  for (token in c("opaque-token", fake_token(exp = NULL), "a.bm90anNvbg.c")) {
    expect_equal(renewals(token, 22 * 3600), 1L)
    expect_equal(renewals(token, 23 * 3600), 2L)
  }
  # A key about to expire gives short tokens. They must not cause an exchange per request.
  expect_equal(renewals(fake_token(exp = 1800), 1500), 1L)
  expect_equal(renewals(fake_token(exp = 1800), 1700), 2L)
})

test_that("an early rejection renews the token and replays the request once", {
  server <- fake_garmin(list(unauthorized, empty_page))
  expect_true(read_once(test_client(server))$complete)
  expect_equal(server$exchanges, 2L)
  expect_length(server$requests, 2)
  expect_equal(server$requests[[2]]$authorization, paste("Bearer", fake_token(2)))
})

test_that("a second rejection stops, and the key is not tried again until it changes", {
  server <- fake_garmin(list(unauthorized, unauthorized, empty_page))
  key_file <- local_key_file()
  client <- test_client(server, key_file = key_file)
  error <- expect_garmin_error(read_once(client), "authentication_failed")
  expect_equal(error$status, 401L)
  expect_garmin_error(read_once(client), "authentication_failed")
  expect_equal(server$exchanges, 2L)
  expect_length(server$requests, 2)

  writeLines("SYNTHETIC-KEY-replacement", key_file)
  expect_true(read_once(client)$complete)
})

test_that("a revoked key is exchanged once and never repeated", {
  for (status in c(401, 403)) {
    server <- fake_garmin(tokens = list(respond("", status)))
    client <- test_client(server)
    for (i in 1:3) expect_garmin_error(read_once(client), "authentication_failed")
    expect_equal(server$exchanges, 1L)
  }
})

test_that("a failed exchange is not retried automatically but can succeed later", {
  answers <- list(
    garmin_error("network_failure", "token_exchange"), respond("", 503), respond(fake_token())
  )
  server <- fake_garmin(list(empty_page), tokens = answers)
  time <- fake_time()
  client <- test_client(server, time)
  expect_garmin_error(read_once(client), "network_failure")
  expect_garmin_error(read_once(client), "provider_unavailable")
  expect_equal(server$exchanges, 2L)
  expect_length(time$waits, 0)
  expect_true(read_once(client)$complete)
})

test_that("a refused permission does not cost a new token", {
  server <- fake_garmin(list(respond("", 403)))
  expect_garmin_error(read_once(test_client(server)), "authorization_denied")
  expect_equal(server$exchanges, 1L)
})

test_that("clients do not share tokens", {
  first <- fake_garmin(list(empty_page))
  second <- fake_garmin(list(empty_page))
  read_once(test_client(first))
  read_once(test_client(second))
  expect_equal(c(first$exchanges, second$exchanges), c(1L, 1L))
})

test_that("secrets do not appear in errors, printed objects, status or logs", {
  secrets <- "SYNTHETIC-|Bearer|ApiKey"
  leaky <- function(status) {
    function(request) respond(paste("echo", request$authorization), status, type = "text/plain")
  }
  shown <- function(object) {
    paste(utils::capture.output(print(object), utils::str(object)), collapse = "\n")
  }
  for (status in c(200, 302, 400, 401, 403, 404, 429, 500, 503)) {
    in_data <- fake_garmin(rep(list(leaky(status)), 6))
    in_token <- fake_garmin(tokens = list(leaky(status)))
    for (server in list(in_data, in_token)) {
      client <- test_client(server)
      error <- tryCatch(read_once(client), error = identity)
      expect_s3_class(error, "garmin_error")
      expect_no_match(paste(conditionMessage(error), shown(unclass(error))), secrets)
      expect_no_match(utils::capture.output(print(client)), secrets)
    }
  }

  # The error handler logs the message of anything that escapes a request.
  api <- build_api(function() TRUE, function() stop(error), access = OWNER)
  log <- testthat::capture_messages(
    response <- send_request(api, "GET", "/api/v1/integrations/garmin/status")
  )
  expect_equal(response$status, 500)
  expect_no_match(paste(log, response$body), secrets)
})
