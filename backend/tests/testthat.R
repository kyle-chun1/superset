# Run from the backend directory: Rscript tests/testthat.R [slow | other]
# CI runs the two parts at the same time. "other" is every file that is not in "slow", so no file
# can be left out. Without a part, all files run.
SLOW <- "^sync-(review.*|coverage)$"
part <- commandArgs(trailingOnly = TRUE)
stopifnot(length(part) == 0 || part %in% c("slow", "other"))
testthat::test_dir(
  "tests/testthat", stop_on_failure = TRUE, stop_on_warning = TRUE,
  filter = if (length(part) == 1) SLOW, invert = identical(part, "other")
)
