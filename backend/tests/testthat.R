# Run from the backend directory: Rscript tests/testthat.R
testthat::test_dir("tests/testthat", stop_on_failure = TRUE, stop_on_warning = TRUE)
