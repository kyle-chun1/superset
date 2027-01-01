# Gate 10: a restoration or a stage that is really killed, at each of its steps.

for (point in list(
  list("after the decryption", "read_archive", "after", 1),
  list("before the ledger is applied", "apply_ledger", "before", 1),
  list("before the safety state is taken over", "take_over_safety_state", "before", 1),
  list("before the plan is saved", "write_private_json", "before", 1)
)) {
  test_that(paste("the preparation of a restoration killed", point[[1]]), {
    store <- filled_vault()
    old <- back_up(store)
    delete_now(store, deletion_items("activity id:41"))
    state <- data_state(store$con)
    status <- killed_in(store, function(store, name, identity) {
      restore_plan(store, name, identity)
    }, point[[2]], point[[3]], point[[4]], old$name, identities()$one)
    expect_equal(status, -9)
    expect_equal(data_state(store$con), state)
    expect_maintenance_error(
      "restore_unprepared", activate_now(store, "000000000000")
    )
    plan <- restore_plan(store, old$name)
    activate_now(store, plan$confirmation)
    store <- reopened(store)
    expect_equal(sql(store, "SELECT identity_key FROM raw_records")$identity_key, "id:42")
    expect_false(file.exists(restore_folder(store$path)))
  })
}

for (point in list(
  list("when only the journal is there", "exchange_databases", "before", 1),
  list("with no database at its place", "file.rename", "after", 2),
  list("when the new database has its name", "file.rename", "after", 3),
  list("before the journal is removed", "lift_suspension", "before", 1)
)) {
  test_that(paste("the exchange of a restoration killed", point[[1]]), {
    store <- filled_vault()
    old <- back_up(store)
    delete_now(store, deletion_items("activity id:41"))
    plan <- restore_plan(store, old$name)
    DBI::dbDisconnect(store$con)
    status <- killed_in(store, function(store, code) {
      DBI::dbDisconnect(store$con)
      activate_now(store, code)
    }, point[[2]], point[[3]], point[[4]], plan$confirmation)
    expect_equal(status, -9)
    # Nobody sees half of it, and nobody puts an empty database there.
    expect_error(open_database(store$path), class = "superset_database_error")
    expect_error(initialize_database(store$config, migrations_dir))
    expect_true(continue_restore(store$config)$restored)
    store <- reopened(store)
    expect_equal(sql(store, "SELECT identity_key FROM raw_records")$identity_key, "id:42")
    expect_sound_raw_layer(store, deleted = TRUE)
    expect_null(read_suspension(store$path))
    expect_false(file.exists(restore_folder(store$path)))
  })
}

# What the owner has allowed is counted before it is used, so a killed execution gives nothing back.
for (point in list(
  list("before a request", "send", "before"), list("after an answer", "send", "after"),
  list("after the counting", "count_request", "after")
)) {
  test_that(paste("a stage killed", point[[1]]), {
    s <- local_stage()
    make_ready(s)
    authorize(s, "G2", max_requests = 9, max_files = 0)
    process <- callr::r_bg(function(path, base, name, when, use) {
      for (file in list.files(".", "^helper")) source(file)
      main <- function() {
        s <- local_sync(
          settings = list(history_start = "2030-01-01"), store = open_store(path), base = base
        )
        s$use <- utils::modifyList(use, list(volume = encrypted_volume))
        calls <- 0
        around <- function(original) {
          force(original)
          function(...) {
            calls <<- calls + 1
            if (when == "before" && calls == 3) tools::pskill(Sys.getpid(), tools::SIGKILL)
            result <- original(...)
            if (when == "after" && calls == 3) tools::pskill(Sys.getpid(), tools::SIGKILL)
            result
          }
        }
        if (name == "send") {
          s$provider$send <- around(s$provider$send)
        } else {
          assign(name, around(get(name, globalenv())), globalenv())
        }
        run_stage(s, "G2")
      }
      main()
    }, list(s$path, s$base, point[[2]], point[[3]],
            s$use[c("config", "backup", "source_root")]),
    wd = file.path(backend_root, "tests", "testthat"),
    env = c(callr::rcmd_safe_env(), SUPERSET_ENV = "test", TESTTHAT = "true"))
    process$wait(60000)
    expect_equal(process$get_exit_status(), -9)
    used <- nrow(requests_table(s))
    # In the last case the count was not saved, so the request was not sent either.
    expect_equal(used, if (point[[2]] == "count_request") 2 else 3)
    expect_equal(authorization(s)$executions, 1)
    s$time$wall <- max(s$time$wall, sql(s, "SELECT clock_wall AS t FROM sync_coordinator")$t)
    expect_equal(run_stage(s, "G2")$reason, "lease_held")
    s$time$pass(181)
    run_stage(s, "G2")
    expect_lte(nrow(requests_table(s)), 9)
    expect_equal(nrow(requests_table(s)), used + s$provider$count())
  })
}
