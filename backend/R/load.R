# Source every backend module into `env`. Modules only define functions and
# constants, so order does not matter.
load_backend <- function(root, env = globalenv()) {
  files <- list.files(
    file.path(root, "R"), pattern = "\\.R$", recursive = TRUE, full.names = TRUE
  )
  for (file in files[basename(files) != "load.R"]) {
    sys.source(file, envir = env)
  }
}
