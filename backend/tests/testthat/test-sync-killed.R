# Gate 8.13: processes that are really killed, at the points where it matters. Each is a small
# child process of this test and kills only itself.

# Runs one execution in a new process, which ends without a trace at the nth call of a function:
# before it, or after it and before anything else.
killed_run <- function(s, name, when, nth = 1) {
  process <- callr::r_bg(function(path, base, name, when, nth) {
    for (file in list.files(".", "^helper")) source(file)
    calls <- 0
    end_here <- function(moment) {
      if (moment == when && calls == nth) tools::pskill(Sys.getpid(), tools::SIGKILL)
    }
    around <- function(original) {
      force(original)
      function(...) {
        calls <<- calls + 1
        end_here("before")
        result <- original(...)
        end_here("after")
        result
      }
    }
    main <- function() {
      store <- open_store(path)
      s <- local_sync(settings = list(), store = store, base = base)
      add_story(s)
      if (name == "send") {
        s$provider$send <- around(s$provider$send)
      } else if (name == "decode") {
        s$decode <- around(s$decode)
      } else {
        assign(name, around(get(name, globalenv())), globalenv())
      }
      s$run("incremental")
    }
    main()
  }, list(s$path, s$base, name, when, nth), wd = file.path(backend_root, "tests", "testthat"),
  env = c(callr::rcmd_safe_env(), SUPERSET_ENV = "test", TESTTHAT = "true"))
  withr::defer(process$kill())
  process$wait(60000)
  process$get_exit_status()
}

reference <- local({
  value <- NULL
  function() {
    if (is.null(value)) {
      s <- local_sync(settings = list())
      add_story(s)
      s$run("incremental")
      value <<- sync_content(s)
    }
    value
  }
})

# `saved` is what may already be there when the process ends.
points <- list(
  list("work acquisition", "start_work", "after", 1),
  list("request accounting", "count_request", "after", 2),
  list("request dispatch", "send", "before", 3),
  list("response receipt", "send", "after", 3),
  list("privacy filtering", "filter_record", "after", 1),
  list("raw persistence, not committed", "save_window_page", "after", 1),
  list("raw persistence, committed", "ingest_page", "after", 1),
  list("canonical interpretation, not committed", "save_interpretation", "after", 1),
  list("canonical interpretation, committed", "normalize_batch", "after", 1),
  list("decoding, with the file on the disk", "decode", "before", 1),
  list("recording validation", "save_identity_check", "after", 1),
  list("coverage", "mark_coverage", "after", 1),
  list("completion of an item", "finish_work", "after", 2),
  list("orderly end", "finish_run", "before", 1)
)
for (point in points) {
  test_that(paste("G8.13 killed at:", point[[1]]), {
    s <- local_sync(settings = list())
    add_story(s)
    expect_equal(killed_run(s, point[[2]], point[[3]], point[[4]]), -9)
    left <- sql(s, "SELECT state FROM sync_runs")$state
    expect_equal(left, "running")
    sent <- nrow(requests_table(s))
    if (point[[2]] == "decode") expect_length(workspaces_in(s$base), 1)
    # The lease protects what may still be on its way.
    s$time$wall <- max(s$time$wall, sql(s, "SELECT clock_wall AS t FROM sync_coordinator")$t)
    expect_equal(s$run("incremental")$reason, "lease_held")
    s$time$pass(181)
    expect_equal(s$run("incremental")$state, "finished")
    expect_equal(sync_content(s), reference())
    expect_equal(sql(s, "SELECT state FROM sync_runs ORDER BY run_id")$state[1], "interrupted")
    expect_equal(nrow(requests_table(s)), sent + s$provider$count())
    expect_sound_sync(s)
  })
}
