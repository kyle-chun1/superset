# Run from the backend directory: Rscript tests/lint.R
lints <- lintr::lint_dir(".")
print(lints)
quit(status = as.integer(length(lints) > 0))
