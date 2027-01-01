contract <- yaml::read_yaml(file.path(backend_root, "..", "contracts", "openapi.yaml"))

# Check a flat JSON object against a schema in the OpenAPI document.
expect_matches_schema <- function(object, name) {
  schema <- contract$components$schemas[[name]]
  expect_setequal(names(object), names(schema$properties))
  expect_setequal(schema$required, names(schema$properties))
  for (field in names(object)) {
    rule <- schema$properties[[field]]
    if (!is.null(rule$enum)) expect_true(object[[field]] %in% rule$enum)
    if (identical(rule$type, "string")) expect_type(object[[field]], "character")
  }
}

real_api <- function(config) {
  build_api(function() database_is_healthy(config, migrations_dir), access = OWNER)
}

test_that("health is ok when the database is ready", {
  config <- test_config(local_dir())
  initialize_database(config, migrations_dir)
  response <- send_request(real_api(config), "GET", "/api/v1/health")
  expect_equal(response$status, 200)
  expect_equal(response$json, list(status = "ok", database = "ok"))
  expect_matches_schema(response$json, "Health")
  expect_match(response$headers[["Content-Type"]], "application/json")
  expect_equal(response$headers[["Cache-Control"]], "no-store")
})

test_that("health reports every kind of real database failure as 503", {
  expect_unavailable <- function(config) {
    expect_message(
      response <- send_request(real_api(config), "GET", "/api/v1/health"),
      "database_unhealthy"
    )
    expect_equal(response$status, 503)
    expect_equal(response$json, list(status = "unavailable", database = "unavailable"))
    expect_matches_schema(response$json, "Health")
    expect_no_match(response$body, config$db_path, fixed = TRUE)
  }

  missing <- test_config(local_dir())
  expect_unavailable(missing)
  expect_false(file.exists(missing$db_path))

  corrupt <- test_config(local_dir())
  writeLines(strrep("not a database ", 100), corrupt$db_path)
  expect_unavailable(corrupt)

  unmigrated <- test_config(local_dir())
  with_database(unmigrated$db_path, create = TRUE, function(con) {
    DBI::dbExecute(con, "CREATE TABLE t (x INTEGER)")
  })
  expect_unavailable(unmigrated)

  wrong_environment <- test_config(local_dir())
  initialize_database(test_config(dirname(wrong_environment$db_path), "production"), migrations_dir)
  expect_unavailable(wrong_environment)
})

test_that("errors share one shape and never leak details", {
  api <- build_api(function() stop("secret at /private/path"), access = OWNER)
  expect_message(
    failed <- send_request(api, "GET", "/api/v1/health"), "unhandled_error"
  )
  expect_equal(failed$status, 500)
  expect_no_match(failed$body, "secret|private")
  expect_equal(failed$json$error$code, "internal_error")

  missing <- send_request(api, "GET", "/api/v1/nope")
  expect_equal(missing$status, 404)
  expect_equal(missing$json$error$code, "not_found")

  wrong_method <- send_request(api, "POST", "/api/v1/health")
  expect_equal(wrong_method$status, 405)
  expect_equal(wrong_method$json$error$code, "method_not_allowed")
  expect_equal(wrong_method$headers[["Allow"]], "GET")

  for (response in list(failed, missing, wrong_method)) {
    expect_named(response$json, "error")
    expect_matches_schema(response$json$error, "ErrorDetail")
  }
})

test_that("the contract documents exactly the implemented routes", {
  routes <- build_api(function() TRUE)$routes
  expect_setequal(
    names(contract$paths),
    API_ROUTES
  )
  expect_equal(names(routes), "api")
  expect_setequal(names(routes$api$v1), c("health", "integrations", "session", "sync"))
  expect_equal(names(routes$api$v1$sync), "status")
  expect_equal(names(routes$api$v1$integrations), "garmin")
  expect_equal(names(routes$api$v1$integrations$garmin), "status")
})

test_that("Garmin status matches the contract in every state and reveals nothing", {
  key_file <- local_key_file()
  unsafe <- local_key_file(mode = "0644")
  cases <- list(
    disabled = list(enabled = FALSE),
    not_configured = list(enabled = TRUE),
    configuration_invalid = list(enabled = TRUE, key_file = unsafe),
    configuration_invalid = list(enabled = TRUE, problem = "SUPERSET_GARMIN_X is wrong"),
    live_unverified = list(enabled = TRUE, key_file = key_file)
  )
  states <- contract$components$schemas$GarminStatus$properties$status$enum
  expect_setequal(names(cases), states)
  for (i in seq_along(cases)) {
    api <- build_api(function() TRUE, function() {
      garmin_status(cases[[i]], dirname(backend_root))
    }, access = OWNER)
    response <- send_request(api, "GET", "/api/v1/integrations/garmin/status")
    expect_equal(response$status, 200)
    expect_equal(response$json, list(status = names(cases)[i], live_verified = FALSE))
    expect_matches_schema(response$json, "GarminStatus")
    expect_no_match(response$body, "SYNTHETIC|garmin-key|SUPERSET_|/")
  }
  # The key is not read: a status needs no permission to open the file.
  Sys.chmod(key_file, "0000")
  unread <- garmin_status(cases$live_unverified, dirname(backend_root))
  expect_equal(unread$status, "live_unverified")
})
