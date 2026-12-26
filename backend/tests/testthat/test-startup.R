run_backend <- function(..., args = "--init-db") {
  withr::local_dir(backend_root)
  output <- suppressWarnings(system2(
    file.path(R.home("bin"), "Rscript"), c("plumber.R", args),
    env = paste0(names(c(...)), "=", c(...)), stdout = TRUE, stderr = TRUE
  ))
  list(status = attr(output, "status") %||% 0L, output = paste(output, collapse = "\n"))
}

test_that("--init-db creates an owner-only database and can be repeated", {
  path <- file.path(local_dir(), "db", "x.sqlite")
  settings <- c(SUPERSET_ENV = "test", SUPERSET_DB_PATH = path)
  first <- run_backend(settings)
  expect_equal(first$status, 0L)
  expect_match(first$output, '"migrations_applied":1', fixed = TRUE)
  expect_equal(format(file.mode(path)), "600")
  expect_match(run_backend(settings)$output, '"migrations_applied":0', fixed = TRUE)
})

test_that("invalid startup exits with an error", {
  bad <- run_backend(c(SUPERSET_ENV = "test", SUPERSET_HOST = "0.0.0.0"), args = character())
  expect_equal(bad$status, 1L)
  expect_match(bad$output, "startup_failed.*loopback")
  expect_equal(run_backend(c(SUPERSET_ENV = "test"), args = "--typo")$status, 1L)
})
