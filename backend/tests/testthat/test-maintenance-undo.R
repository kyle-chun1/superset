# The undo of an exchange only moves files. So it is tested with small ones, stopped at every step.
# That a whole restoration gets there is tested in test-maintenance-restore.R.

OLD_FILES <- c("old", "old wal", "old shm")
NEW_FILES <- c("new", "new wal", "new shm")
with_companions <- function(path) paste0(path, c("", "-wal", "-shm"))

# The files right before an undo, and its journal. `old` says where the old database is.
undo_case <- function(old, earlier = NULL, env = parent.frame()) {
  path <- file.path(normalizePath(local_dir(env)), "test.sqlite")
  stamp <- exchange_stamp()
  kept <- paste0(path, ".replaced-", stamp)
  put <- function(base, lines) Map(writeLines, lines, with_companions(base))
  if (old == "moved") put(kept, OLD_FILES)
  put(path, if (old == "in place") OLD_FILES else NEW_FILES)
  suspend_database(path, "access", "restoring", stamp = stamp, staged_sha256 = strrep("0", 64),
                   fingerprint = if (old == "missing") "missing" else "x", earlier = earlier)
  list(path = path, config = list(db_path = path))
}

# Call `fn`, and stop before or after one of the calls that move or save something. Returns how
# many there were.
stopped_at <- function(step, after, fn) {
  names <- c("sync_to_disk", "write_private_json", "lift_suspension", paste0("file", ".rename"))
  originals <- lapply(names, get)
  on.exit({
    for (i in 1:3) assign(names[i], originals[[i]], globalenv())
    rm(list = names[4], envir = globalenv())
  })
  seen <- new.env()
  seen$count <- 0
  Map(function(name, original) {
    force(original)
    assign(name, function(...) {
      seen$count <- now <- seen$count + 1
      if (now == step && !after) stop("stopped here")
      result <- original(...)
      if (now == step) stop("stopped here")
      result
    }, globalenv())
  }, names, originals)
  expect_error(fn())
  seen$count
}

test_that("an undo that is interrupted anywhere loses nothing", {
  earlier <- list(scope = "writes", reason = "references_broken", note = "kept")
  read <- function(path) vapply(with_companions(path), readLines, "", USE.NAMES = FALSE)
  for (case in list(
    list(old = "moved"), list(old = "moved", earlier = earlier), list(old = "missing"),
    # The prepared copy disappeared before anything was moved.
    list(old = "in place")
  )) {
    run <- function(step, after) {
      made <- undo_case(case$old, case$earlier, parent.frame())
      made$steps <- stopped_at(step, after, function() continue_restore(made$config))
      made
    }
    total <- run(Inf, FALSE)$steps
    expect_gt(total, 5)
    for (step in seq_len(total)) {
      for (after in c(FALSE, TRUE)) {
        at <- paste(case$old, step, after)
        made <- run(step, after)
        if (identical(read_suspension(made$path)$reason, "restoring")) {
          expect_maintenance_error("restore_unprepared", continue_restore(made$config))
        }
        expect_equal(read_suspension(made$path)$note, case$earlier$note, info = at)
        aside <- grep("[0-9a-f]$", leftover_copies(made$path), value = TRUE)
        if (case$old == "missing") {
          expect_false(file.exists(made$path), info = at)
        } else {
          expect_equal(read(made$path), OLD_FILES, info = at)
        }
        # The unexpected file is not in use, and not deleted either.
        if (case$old == "in place") {
          expect_length(aside, 0)
        } else {
          expect_equal(read(aside), NEW_FILES, info = at)
        }
      }
    }
  }
})
