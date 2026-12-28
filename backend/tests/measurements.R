# Run from the backend directory: Rscript tests/measurements.R
# A test fails when the document no longer matches the dictionary.
source("R/load.R")
load_backend(".")
file <- file("../docs/database/measurements.md", "w", encoding = "UTF-8")
writeLines(measurements_document(
  load_dictionary("definitions", "1"), load_fit_dictionary("definitions", "fit/1")
), file)
close(file)
