# Gate 7: a file is only used for an activity if nothing contradicts that, and nothing is lost
# if it is not used.

rules <- load_identity_rules(definitions_dir)
START <- as.numeric(as.POSIXct("2030-01-05 00:00:00", tz = "UTC"))
judge <- function(start = 0, elapsed = 3600, stated = 3600, codes = 1, type = "running", ...) {
  evidence <- list(start = START + start, basis = "lap", device_clock = FALSE, elapsed = elapsed,
                   sports = codes)
  check_identity(
    utils::modifyList(evidence, list(...), keep.null = TRUE),
    list(start_utc = "2030-01-05T00:00:00Z", elapsed_duration_s = stated, source_type_key = type),
    rules
  )
}
outcome <- function(...) judge(...)$outcome
part <- function(name, ...) judge(...)$evidence[[name]]$result

test_that("G7.1 to G7.5 the start decides at exactly 5 and 60 seconds, in both directions", {
  expect_equal(outcome(), "verified")
  for (sign in c(-1, 1)) {
    of <- function(seconds) {
      c(part("start", start = sign * seconds), outcome(start = sign * seconds))
    }
    expect_equal(of(1), c("pass", "verified"))
    expect_equal(of(5), c("pass", "verified"))
    expect_equal(of(5.001), c("review", "review_required"))
    expect_equal(of(6), c("review", "review_required"))
    expect_equal(of(60), c("review", "review_required"))
    expect_equal(of(60.001), c("conflict", "conflict"))
    expect_equal(of(61), c("conflict", "conflict"))
    expect_equal(of(86400), c("conflict", "conflict"))
  }
})

test_that("G7.6 to G7.8 elapsed time has a limit in seconds and one in percent", {
  of <- function(difference, stated) {
    vapply(c(-1, 1), function(sign) {
      part("elapsed", elapsed = stated + sign * difference, stated = stated)
    }, "")
  }
  both <- function(result) rep(result, 2)
  # Short: 5 and 30 seconds are more than 1 and 5 percent.
  expect_equal(of(5, 100), both("pass"))
  expect_equal(of(5.001, 100), both("review"))
  expect_equal(of(30, 100), both("review"))
  expect_equal(of(30.001, 100), both("conflict"))
  # Long: 1 percent of 3,600 is 36 seconds and 5 percent are 180.
  expect_equal(of(36, 3600), both("pass"))
  expect_equal(of(36.001, 3600), both("review"))
  expect_equal(of(180, 3600), both("review"))
  expect_equal(of(180.001, 3600), both("conflict"))
  # Where both limits are the same, and just beside it.
  expect_equal(of(5, 500), both("pass"))
  expect_equal(of(5.01, 501), both("pass"))
  expect_equal(of(5.02, 501), both("review"))
  expect_equal(of(30, 600), both("review"))
  expect_equal(of(30.05, 601), both("review"))
  # The decimal fractions that a computer cannot write exactly decide nothing.
  for (stated in c(0.1, 7.7, 1234.567, 99999.9)) {
    limit <- round(max(5, stated / 100), 3)
    expect_equal(of(limit, stated), both("pass"), info = stated)
  }
})

test_that("G7.9 moving time is never compared with elapsed time", {
  # The activity states only a moving time, and there is no column for it here.
  found <- judge(stated = NA_real_)
  expect_equal(found$evidence$elapsed, list(result = "unverifiable", reason = "not_in_activity"))
  expect_equal(found$outcome, "partially_verified")
  query <- paste(deparse(body(normalize_recording)), deparse(body(save_recording)), collapse = " ")
  expect_match(query, "elapsed_duration_s")
  expect_no_match(query, "moving_duration_s")
})

test_that("G7.10, G7.11 and G7.17 what is missing is named and never guessed", {
  no_file <- compare_start(list(device_clock = FALSE), "2030-01-05T00:00:00Z", rules$start)
  no_activity <- compare_start(
    list(start = START, basis = "lap", device_clock = FALSE), NA_character_, rules$start
  )
  clock <- compare_start(list(device_clock = TRUE), "2030-01-05T00:00:00Z", rules$start)
  expect_equal(no_file, list(result = "unverifiable", reason = "not_in_file"))
  expect_equal(no_activity, list(result = "unverifiable", reason = "not_in_activity"))
  expect_equal(clock, list(result = "unverifiable", reason = "device_clock"))
  # A time that counts from when the device was switched on, in a real set of blocks.
  blocks <- decoded_file("a.zip")$report$recording$blocks
  blocks$laps$fields$start_time$values <- c(100, 102)
  evidence <- recording_evidence(blocks)
  expect_null(evidence$start)
  expect_true(evidence$device_clock)
  # Without a lap, the first sample has to do, and the evidence says so.
  blocks <- decoded_file("a.zip")$report$recording$blocks
  blocks$laps$fields$start_time$values <- c(NA, NA)
  evidence <- recording_evidence(blocks)
  expect_equal(evidence[c("start", "basis")], list(start = START, basis = "sample"))
  expect_null(evidence$elapsed)
})

test_that("G7.12 to G7.15 only documented sports agree or contradict", {
  sport <- function(codes, type) {
    found <- judge(codes = codes, type = type)
    c(found$evidence$sport$result, found$outcome)
  }
  expect_equal(sport(1, "running"), c("equivalent", "verified"))
  expect_equal(sport(1, "trail_running"), c("hierarchical", "verified"))
  expect_equal(sport(2, "cycling"), c("equivalent", "verified"))
  expect_equal(sport(2, "road_cycling"), c("hierarchical", "verified"))
  expect_equal(sport(2, "running"), c("conflict", "conflict"))
  expect_equal(sport(5, "trail_running"), c("conflict", "conflict"))
  expect_equal(sport(1, "cycling"), c("conflict", "conflict"))
  expect_equal(sport(c(1, 2), "running"), c("conflict", "conflict"))
  # Several sports in one file are not supported at all.
  expect_equal(sport(c(1, 3), "running"), c("unsupported", "unsupported"))
  # The rest proves nothing in either direction.
  for (case in list(list(0, "running"), list(99, "running"), list(6, "running"),
                    list(1, "an_invented_type"), list(numeric(), "running"),
                    list(1, NA_character_))) {
    expect_equal(sport(case[[1]], case[[2]]), c("unverifiable", "partially_verified"))
  }
})

test_that("G7.16 to G7.18 a time that agrees is needed, and nothing may contradict it", {
  without <- list(result = "unverifiable")
  decide <- function(start, elapsed, stated) {
    check_identity(
      list(start = start, basis = "lap", device_clock = FALSE, elapsed = elapsed, sports = 1),
      list(
        start_utc = "2030-01-05T00:00:00Z", elapsed_duration_s = stated, source_type_key = "running"
      ),
      rules
    )$outcome
  }
  expect_equal(decide(START, 3600, 3600), "verified")
  expect_equal(decide(START, NULL, 3600), "partially_verified")
  expect_equal(decide(NULL, 3600, 3600), "partially_verified")
  # The same sport and the identifier are not enough.
  expect_equal(decide(NULL, NULL, 3600), "review_required")
  expect_equal(decide(NULL, 3700, 3600), "review_required")
  expect_equal(decide(START, 9999, 3600), "conflict")
  expect_equal(decide(START + 999, 3600, 3600), "conflict")
})

test_that("the evidence holds differences and results, and no time, place or name (G7.26)", {
  found <- judge(start = 3)$evidence
  expect_equal(found$start, list(result = "pass", difference_s = 3, basis = "lap"))
  expect_equal(found$elapsed, list(result = "pass", difference_s = 0))
  expect_equal(found$sport, list(result = "equivalent"))
  expect_no_match(canonical_json(found), "2030|18930|running")
})

# ---- In the database -------------------------------------------------------------------

used <- function(store) sql(store, "SELECT raw_revision_id AS id FROM core_activity_recordings")$id
moved <- function(seconds) {
  function(decoded) {
    blocks <- decoded$report$recording$blocks
    for (block in names(blocks)) {
      for (field in intersect(c("start_time", "timestamp"), names(blocks[[block]]$fields))) {
        values <- blocks[[block]]$fields[[field]]$values
        decoded$report$recording$blocks[[block]]$fields[[field]]$values <- values + seconds
      }
    }
    decoded
  }
}

test_that("G7.19 and G7.20 a quarantined file is stored and not used", {
  for (case in list(list(3600, "conflict"), list(30, "review_required"))) {
    store <- local_recording_store()
    saved <- save_file(store, "a.zip", 1, edit = moved(case[[1]]))
    expect_equal(saved$status, "added")
    done <- recordings(store)
    expect_equal(c(done$outcome, done$reason), c("withheld", case[[2]]))
    expect_equal(count_rows(store, "raw_sample_blocks"), 3)
    for (table in c("recordings", "samples", "laps")) {
      expect_equal(count_rows(store, paste0("core_activity_", table)), 0)
    }
    state <- sql(store, "SELECT * FROM core_recording_states")
    expect_equal(c(state$outcome, state$outdated), c(case[[2]], "0"))
    expect_true(is.na(state$used_revision_id))
    # The activity itself is as it was, with its versions (G7.28).
    expect_equal(count_rows(store, "core_observations"), 1)
    expect_sound_recordings(store)
  }
})

test_that("G7.21 a file that is not accepted does not replace the one in use", {
  store <- local_recording_store()
  first <- save_file(store, "a.zip", 1)$revision_id
  recordings(store)
  before <- sql(store, "SELECT * FROM core_activity_samples")
  second <- save_file(store, "b.zip", 2, edit = moved(3600))$revision_id
  expect_equal(recordings(store)$outcome, "withheld")
  expect_equal(used(store), first)
  expect_equal(sql(store, "SELECT * FROM core_activity_samples"), before)
  state <- sql(store, "SELECT * FROM core_recording_states")
  expect_equal(state$newest_revision_id, second)
  expect_equal(c(state$outcome, state$outdated), c("conflict", "1"))
  # A third file that belongs to it replaces the first one.
  third <- save_file(store, "b.zip", 3)$revision_id
  expect_equal(recordings(store)$outcome, "changed")
  expect_equal(used(store), third)
  expect_equal(sql(store, "SELECT outdated FROM core_recording_states")$outdated, 0)
  expect_sound_recordings(store)
})

test_that("G7.22 and G7.24 a corrected activity settles a conflict without another download", {
  store <- local_recording_store()
  file <- save_file(store, "a.zip", 1, edit = moved(3600))$revision_id
  recordings(store)
  expect_length(used(store), 0)
  save_list(store, 2, startTimeGMT = quoted("2030-01-05 01:00:00"),
            startTimeLocal = quoted("2030-01-04 20:00:00"))
  normalize(store)
  expect_equal(recordings(store)$outcome, "created")
  expect_equal(used(store), file)
  history <- sql(store, "SELECT raw_revision_id AS file, observation_version_id AS version, rules,
      outcome, length(rules_sha256) AS hash, json_extract(
        evidence, '$.start.difference_s'
      ) AS seconds
    FROM core_recording_checks ORDER BY rowid")
  expect_equal(history$outcome, c("conflict", "partially_verified"))
  expect_equal(history$file, c(file, file))
  expect_equal(history$version, 1:2)
  expect_equal(history$seconds, c(3600, 0))
  expect_equal(unique(history$hash), 64)
  expect_sound_recordings(store)
})

test_that("an activity that is corrected away from its recording quarantines it", {
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  recordings(store)
  save_list(store, 2, startTimeGMT = quoted("2030-01-06 01:00:00"),
            startTimeLocal = quoted("2030-01-05 20:00:00"))
  normalize(store)
  expect_equal(recordings(store)$reason, "conflict")
  expect_length(used(store), 0)
  expect_equal(count_rows(store, "raw_sample_blocks"), 3)
  expect_sound_recordings(store)
})

test_that("rules that were used cannot change their content", {
  store <- local_recording_store()
  save_file(store, "a.zip", 1)
  recordings(store)
  rules <- fit_rules()
  rules$identity$sha256 <- strrep("0", 64)
  run_sql(store, "UPDATE core_activity_recordings SET raw_revision_id = raw_revision_id")
  save_file(store, "b.zip", 2, rules = rules)
  expect_equal(recordings(store, rules)$reason, "definition_changed")
})

test_that("G7.23 and G7.25 a lasting conflict is looked at once more each way and stays", {
  s <- local_sync()
  s$provider$add(invented_activity(1, "2030-06-14 12:00:00", file_start = SYNC_NOW - 10 * DAY))
  s$run()
  # The list and the detail, then the detail and the file once more.
  expect_equal(c(s$provider$count("activity_detail"), s$provider$count("activity_file")), c(2, 2))
  expect_equal(recording_state(s)$outcome, "conflict")
  expect_equal(count_rows(s, "core_activity_recordings"), 0)
  for (i in 1:5) {
    s$time$pass(DAY)
    s$run()
  }
  expect_equal(c(s$provider$count("activity_detail"), s$provider$count("activity_file")), c(2, 2))
  expect_equal(sync_state(s)$recordings$conflict, 1)
  expect_equal(workspaces_in(s$base), character())
  # Garmin has the right file in the end.
  s$provider$change("1", file_start = NULL)
  s$time$pass(181 * DAY)
  s$run()
  expect_equal(recording_state(s)$outcome, "partially_verified")
  expect_sound_sync(s)
})

test_that("a matching sport makes a file verified, and another one a conflict", {
  s <- local_sync()
  s$provider$add(
    invented_activity(1, "2030-06-14 12:00:00", sport = 1),
    invented_activity(2, "2030-06-13 12:00:00", sport = 2),
    invented_activity(3, "2030-06-12 12:00:00", sport = 3)
  )
  s$run("incremental")
  expect_equal(recording_state(s)$outcome, c("verified", "conflict", "unsupported"))
  expect_equal(count_rows(s, "core_activity_recordings"), 1)
  expect_equal(count_rows(s, "raw_sample_blocks"), 9)
  # Trying again cannot help with a kind of file that is not supported.
  expect_equal(sum(endsWith(s$provider$paths("activity_file"), "/3")), 1)
})
