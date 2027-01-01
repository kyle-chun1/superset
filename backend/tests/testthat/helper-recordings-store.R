# A store with one activity, and recordings from the synthetic original files.
fit_rules <- function() load_recording_rules(definitions_dir)

decoded_files <- new.env()
decoded_file <- function(name) {
  if (is.null(decoded_files[[name]])) {
    decoded_files[[name]] <- run_decoder(
      recording_files(name), 60, decoder_root, policy = fit_rules()$policy_file
    )
  }
  decoded_files[[name]]
}

save_file <- function(store, name, minute, id = "5", rules = fit_rules(), edit = identity) {
  batch <- start_batch(store$con, store$source_id, "original_file")
  result <- ingest_original_file(
    store$con, rules, batch, id, name, at(minute),
    decode = function(file, ...) edit(decoded_file(file))
  )
  if (result$status == "refused") {
    finish_batch(store$con, batch, "failed", "invalid_input")
  } else {
    finish_batch(store$con, batch, "complete")
  }
  c(result, batch_id = batch)
}

recordings <- function(store, rules = fit_rules()) normalize_recordings(store$con, rules)

# The synthetic files start at 2030-01-05 00:00:00 UTC. An activity only gets a recording that
# belongs to it, so it has to start then too.
save_recorded <- function(store, minute, ..., id = "5") {
  save_list(
    store, minute, startTimeGMT = quoted("2030-01-05 00:00:00"),
    startTimeLocal = quoted("2030-01-04 19:00:00"), ..., id = id
  )
}
save_recorded_detail <- function(store, minute, ..., id = "5") {
  save_detail(
    store, minute, summaryDTO.startTimeGMT = quoted("2030-01-05 00:00:00"),
    summaryDTO.startTimeLocal = quoted("2030-01-04 19:00:00"), ..., id = id
  )
}

local_recording_store <- function(env = parent.frame()) {
  store <- local_store(env)
  save_recorded(store, 0)
  normalize(store)
  store
}

# What the schema alone cannot guarantee, checked with plain SQL.
expect_sound_recordings <- function(store, deleted = FALSE) {
  none <- function(query) testthat::expect_equal(nrow(sql(store, query)), 0, info = query)
  expect_sound_canonical_layer(store, deleted)
  none("SELECT * FROM raw_record_revisions v JOIN raw_records r USING (raw_record_id)
        WHERE (operation = 'original_file') <> (3 =
          (SELECT count(*) FROM raw_sample_blocks b WHERE b.raw_revision_id = v.raw_revision_id))")
  none("SELECT observation_id FROM core_activity_recordings c WHERE
          sample_count <> (SELECT count(*) FROM core_activity_samples s
                           WHERE s.observation_id = c.observation_id) OR
          lap_count <> (SELECT count(*) FROM core_activity_laps l
                        WHERE l.observation_id = c.observation_id)")
  none("SELECT observation_id FROM core_activity_samples GROUP BY 1
        HAVING max(sample_sequence) <> count(*)")
  none("SELECT * FROM core_activity_samples
        WHERE observation_id NOT IN (SELECT observation_id FROM core_activity_recordings)")
  # The recording comes from a file of the same activity.
  none("SELECT * FROM core_activity_recordings c JOIN core_observations o USING (observation_id)
        JOIN raw_record_revisions v USING (raw_revision_id) JOIN raw_records r USING (raw_record_id)
        WHERE r.operation <> 'original_file' OR r.identity_key <> o.identity_key
           OR r.source_id <> o.source_id")
  # Blocks are read here with other code than the application's: gzip on a file.
  blocks <- DBI::dbGetQuery(store$con, "SELECT * FROM raw_sample_blocks")
  for (i in seq_len(nrow(blocks))) {
    testthat::expect_equal(
      paste0(openssl::sha256(charToRaw(block_content(blocks$content[[i]])))),
      blocks$content_sha256[i]
    )
  }
}

block_content <- function(content) {
  file <- tempfile(fileext = ".gz")
  on.exit(unlink(file))
  writeBin(content, file)
  processx::run("gzip", c("-dc", file))$stdout
}
