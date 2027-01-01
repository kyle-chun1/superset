# The stored form of a recording, and the interpretation of it. No database.

prepared <- function(name) prepare_recording(decoded_file(name), fit_rules())
blocks_of <- function(name) {
  stored <- prepared(name)$blocks
  lapply(stats::setNames(nm = BLOCK_KINDS), function(kind) unpack_block(stored[[kind]], kind))
}
expect_code <- function(object, code) {
  error <- tryCatch(object, ingest_error = identity)
  expect_s3_class(error, "ingest_error")
  expect_equal(error$code, code)
}

test_that("blocks come back exactly, whichever tool reads them", {
  stored <- prepared("a.zip")$blocks
  given <- decoded_file("a.zip")$report$recording$blocks
  read <- blocks_of("a.zip")
  for (kind in BLOCK_KINDS) {
    # Ordinary gzip, with the size and hash of the text before compression.
    text <- block_content(stored[[kind]]$content)
    expect_equal(nchar(text, "bytes"), stored[[kind]]$bytes)
    expect_equal(paste0(openssl::sha256(charToRaw(text))), stored[[kind]]$sha256)
    expect_equal(read[[kind]]$rows, given[[kind]]$rows)
    for (name in names(given[[kind]]$fields)) {
      from <- given[[kind]]$fields[[name]]
      to <- read[[kind]]$fields[[name]]
      expect_equal(to[order(names(to))], from[order(names(from))], info = name)
    }
  }
  # The largest whole number that a field can hold, digit by digit.
  expect_match(
    block_content(stored$samples$content), "[0,210,430,4294967294,650,null]", fixed = TRUE
  )
})

test_that("the same content always gives the same text", {
  rules <- fit_rules()
  recording <- decoded_file("a.zip")$report$recording
  for (kind in BLOCK_KINDS) {
    block <- recording$blocks[[kind]]
    spec <- rules$policy[[kind]]
    text <- block_text(kind, block, spec)
    shuffled <- list(fields = rev(lapply(block$fields, rev)), rows = block$rows)
    spec$fields <- rev(spec$fields)
    expect_identical(block_text(kind, shuffled, spec), text)
    expect_identical(gzip_bytes(charToRaw(text)), gzip_bytes(charToRaw(text)))
  }
  # On every platform. Confirmed with Python: json.dumps() with sorted keys and no spaces.
  hashes <- vapply(prepared("a.zip")$blocks, `[[`, "", "sha256")
  expect_equal(
    unname(substr(hashes, 1, 16)), c("8409aa46bebe7a0c", "134fb9e6b3d25d8b", "8792209dda6ff855")
  )
})

test_that("a damaged block is never used", {
  block <- prepared("a.zip")$blocks$samples
  damaged <- function(..., kind = "samples") {
    expect_code(unpack_block(utils::modifyList(block, list(...)), kind), "block_damaged")
  }
  content <- block$content
  for (place in c(1, 12, length(content) %/% 2)) {
    changed <- content
    changed[place] <- xor(changed[place], as.raw(0x10))
    damaged(content = changed)
  }
  damaged(content = content[1:100])
  damaged(content = raw())
  # Something after the end, also when it is a gzip file itself.
  damaged(content = c(content, as.raw(1)))
  # A file name in the header.
  named <- c(content[1:3], as.raw(8), content[5:10], charToRaw("P"), raw(1))
  damaged(content = c(named, content[-(1:10)]))
  damaged(content = c(content, gzip_bytes(charToRaw("PRIVATE"))))
  damaged(sha256 = strrep("0", 64))
  damaged(bytes = block$bytes - 1)
  damaged(bytes = block$bytes + 1)
  damaged(rows = block$rows + 1)
  damaged(kind = "laps")
  # Right size and hash, but not a block that this version could have written.
  text <- block_content(content)
  forged <- list(
    sub("fit-block/1", "fit-block/2", text), sub("\"rows\":6", "\"rows\":5", text),
    sub("[120,null", "[255,null", text, fixed = TRUE),
    sub("[120,null", "[120.5,null", text, fixed = TRUE),
    sub("[120,null", "[\"PRIVATE\",null", text, fixed = TRUE),
    sub("[120,null", "[null,null", text, fixed = TRUE),
    sub("[120,null", "[120,121", text, fixed = TRUE), "[]", "{", "{}", "5",
    "[1,2]", "\"x\"", '{"format":"fit-block/1","kind":"samples","rows":6,"fields":{"a":5}}'
  )
  for (changed in forged) {
    expect_code(unpack_block(pack_block(changed, 6), "samples"), "block_damaged")
  }
})

test_that("unpacking stops at the limit", {
  # 40 MiB of zeros in 40 KiB.
  bomb <- gzip_bytes(raw(40 * 1024^2))
  expect_lt(length(bomb), 1e5)
  expect_null(gunzip_bytes(bomb, 1000))
  expect_length(gunzip_bytes(gzip_bytes(raw(1000)), 1000), 1000)
  expect_code(
    unpack_block(list(rows = 1, bytes = 40 * 1024^2, sha256 = "", content = bomb), "samples"),
    "block_damaged"
  )
  expect_code(pack_block(strrep("0", BLOCK_MAX_BYTES + 1), 1), "input_too_large")
})

test_that("a gzip file is right for every checksum", {
  # One in 16 checksums starts with a zero, which must not get lost.
  texts <- lapply(paste0("t", 1:200), charToRaw)
  crc <- vapply(texts, digest::digest, "", algo = "crc32", serialize = FALSE)
  expect_true(any(startsWith(crc, "0")))
  for (text in texts[startsWith(crc, "0")]) {
    packed <- gzip_bytes(text)
    expect_equal(block_content(packed), rawToChar(text))
    expect_equal(gunzip_bytes(packed, 100), text)
  }
})

test_that("the known reasons are those of the decoder", {
  files <- file.path(decoder_root, c("fit.mjs", "zip.mjs", "inspect.mjs", "extract.mjs"))
  source <- unlist(lapply(files, readLines))
  lines <- grep("Refused[(]|refuse[(]|fail[(]", source, value = TRUE)
  codes <- unlist(regmatches(lines, gregexpr("(?<=')[a-z]+(_[a-z]+)+(?=')", lines, perl = TRUE)))
  of_process <- c("decoder_unavailable", "isolation_unavailable", "memory_limit", "output_limit",
                  "timeout")
  expect_setequal(c(codes, of_process), DECODER_REFUSALS)
})

test_that("the decoder's answer is not taken on trust", {
  for (error in list("PRIVATE-MARKER", "secret_place", 12345, list("PRIVATE"))) {
    expect_equal(
      prepare_recording(list(report = list(error = error)), fit_rules()),
      list(refused = "decoder_failed")
    )
  }
  good <- decoded_file("a.zip")
  refused <- function(edit, code = "recording_invalid") {
    changed <- good
    changed$report$recording <- edit(changed$report$recording)
    expect_code(prepare_recording(changed, fit_rules()), code)
  }
  samples <- function(edit) {
    function(recording) {
      recording$blocks$samples <- edit(recording$blocks$samples)
      recording
    }
  }
  refused(samples(function(b) {
    b$fields$position_lat <- b$fields$heart_rate
    b
  }))
  refused(samples(function(b) {
    b$fields$heart_rate <- NULL
    b
  }))
  refused(samples(function(b) {
    b$fields$heart_rate$note <- "PRIVATE"
    b
  }))
  for (value in list(255, -1, 1.5, Inf, NaN, NA)) {
    refused(samples(function(b) {
      b$fields$heart_rate$values[1] <- value
      b
    }))
  }
  refused(samples(function(b) {
    b$fields$heart_rate$invalid <- NULL
    b
  }))
  refused(function(r) {
    r$blocks$timer_events$fields$event$values[1] <- 9
    r
  })
  refused(function(r) {
    r$blocks$sessions <- r$blocks$laps
    r
  })
  refused(function(r) utils::modifyList(r, list(profile = "PRIVATE")))
  refused(function(r) utils::modifyList(r, list(unsupported = "PRIVATE")))
  # Timer events without a readable kind.
  refused(function(r) {
    unknown <- list(invalid = rbind(c(1, 2)))
    r$blocks$timer_events$fields[c("event", "event_type")] <- list(unknown, unknown)
    r
  })
  for (value in list("1", 2, -1, NULL)) {
    refused(function(r) {
      r$sessions <- value
      r
    })
  }
  for (value in list(512345678, "3", 1.5)) {
    refused(function(r) utils::modifyList(r, list(unlisted_fields = value)))
  }
  # Text where a structure belongs.
  refused(function(r) "PRIVATE")
  refused(function(r) utils::modifyList(r, list(blocks = "PRIVATE")))
  refused(function(r) {
    r$blocks$laps <- "PRIVATE"
    r
  })
  refused(samples(function(b) {
    b$fields$heart_rate <- "PRIVATE"
    b
  }))
  expect_code(prepare_recording(list(report = "PRIVATE"), fit_rules()), "recording_invalid")
  # Another parser or field table than the one the rules name.
  refused(function(r) utils::modifyList(r, list(field_table = "21.200")), "definition_changed")
})

# ---- Interpretation -----------------------------------------------------------------

test_that("scale, offset and the reason for a gap are applied once", {
  result <- interpret_recording(blocks_of("a.zip"), fit_rules()$dictionary)
  # Worked out by hand from the numbers in fullRun().
  expect_equal(result$time_base_utc, "2030-01-05T00:00:00Z")
  expect_equal(result$time_resolution_ms, 1000L)
  s <- result$samples
  expect_equal(s$offset_ms, c(0, 1000, 1000, 3000, 2000, NA))
  # Zero is not a heart rate, but it is a speed and a power.
  expect_equal(s$hr_bpm, c(120, NA, NA, 254, 124, NA))
  # 2500 and nothing, 2600 and 2601, 4294967294 and nothing, nothing and 100.
  expect_identical(s$speed_mps, c(0, 2.5, NA, 4294967.294, 0.1, NA))
  expect_identical(s$cadence_rpm, c(85.5, 86, NA, 0, 87 + 127 / 128, NA))
  expect_equal(s$power_w, c(0, 210, NA, 65534, 220, NA))
  expect_identical(s$distance_m, c(0, 2.5, 5.1, 42949672.94, 15.5, NA))
  # 2600 / 5 - 500 = 20. The second sample has only the older field.
  expect_identical(s$elevation_m, c(20, 20.2, 20.4, -500, 20.6, NA))
  l <- result$laps
  expect_equal(l$start_offset_ms, c(0, 2000))
  expect_equal(l$elapsed_s, c(2.5, 2))
  expect_equal(l$timer_s, c(2.4, NA))
  expect_equal(l$distance_m, c(7.3, 0))
  expect_equal(l$avg_hr_bpm, c(121, NA))
  expect_equal(l$avg_speed_mps, c(2.9, 3))
  expect_equal(l$avg_cadence_rpm, c(85.5, 86))
  expect_equal(l$avg_power_w, c(205, NA))
  expect_equal(l$elevation_gain_m, c(3, NA))
  expect_equal(l$elevation_loss_m, c(0, 2))
  expect_equal(l$lap_trigger, c("manual", NA))
  expect_setequal(paste(result$issues$path, result$issues$code), c(
    "samples.enhanced_speed source_disagreement", "samples.heart_rate positive",
    "laps.lap_trigger unknown_code"
  ))
})

test_that("raw-only fields have no column and can be rebuilt with their units", {
  result <- interpret_recording(blocks_of("a.zip"), fit_rules()$dictionary)
  expect_length(result$samples, 7)
  expect_length(result$laps, 11)
  blocks <- blocks_of("a.zip")
  value <- function(kind, name) {
    decode_fit(list(
      values = blocks[[kind]]$fields[[name]]$values, about = blocks[[kind]]$spec$fields[[name]]
    ))
  }
  unit <- function(name) blocks$samples$spec$fields[[name]]$unit
  expect_equal(value("samples", "vertical_ratio"), c(7.5, NA, 7.51, 0.01, 7.52, NA))
  expect_equal(value("samples", "vertical_oscillation"), c(80.1, NA, 80.2, 0.1, 80.3, NA))
  expect_equal(value("samples", "stance_time"), c(245.1, NA, 245.2, 0.1, 245.3, NA))
  expect_equal(value("samples", "step_length"), c(1100, NA, 1100.1, 0.1, 1100.2, NA))
  expect_equal(value("samples", "cycle_length16"), c(2.2, NA, 2.21, 0.01, 2.22, NA))
  names <- c("vertical_ratio", "step_length", "cycle_length16", "accumulated_power")
  expect_equal(vapply(names, unit, "", USE.NAMES = FALSE), c("%", "mm", "m", "W"))
  # The device's maximum is not the largest sample, and neither replaces the other.
  expect_equal(value("laps", "max_heart_rate"), c(150, NA))
  expect_equal(max(result$samples$hr_bpm, na.rm = TRUE), 254)
  expect_equal(value("laps", "avg_vertical_ratio")[1], 7.5)
  expect_equal(value("laps", "avg_step_length")[1], 1100)
})

test_that("two forms of one quantity are compared without a preference or tolerance", {
  metric <- list(
    sources = list(
      list(path = "samples.enhanced_speed", conversion = "fit_scale"),
      list(path = "samples.speed", conversion = "fit_scale")
    ), validation = "finite"
  )
  block <- function(enhanced, ordinary) {
    about <- list(scale = 1000, offset = 0)
    list(
      rows = length(enhanced), fields = list(
        enhanced_speed = list(values = enhanced), speed = list(values = ordinary)
      ), spec = list(fields = list(enhanced_speed = about, speed = about))
    )
  }
  found <- interpret_metric(metric, block(c(2500, 2500, NA, 0, NA), c(2500, 2501, 7, NA, NA)), 0)
  expect_equal(found$values, c(2.5, NA, 0.007, 0, NA))
  expect_equal(found$codes, "source_disagreement")
  # Every number of the older field gives the same quotient in both forms.
  all <- as.numeric(0:65534)
  same <- interpret_metric(metric, block(all, all), 0)
  expect_identical(same$values, all / 1000)
  expect_length(same$codes, 0)
})

test_that("a fraction of a cadence means nothing alone", {
  metric <- load_fit_dictionary(definitions_dir, "fit/1")$domains$activity_samples$metrics[[4]]
  expect_equal(metric$metric, "sample.cadence")
  block <- list(rows = 4, fields = list(
    cadence = list(values = c(80, NA, 80, 0)), fractional_cadence = list(values = c(NA, 64, 1, 0))
  ), spec = list(fields = list(
    cadence = list(scale = 1, offset = 0), fractional_cadence = list(scale = 128, offset = 0)
  )))
  expect_identical(interpret_metric(metric, block, 0)$values, c(80, NA, 80 + 1 / 128, 0))
})

test_that("times on the device's own clock get no date", {
  result <- interpret_recording(blocks_of("device_time.zip"), fit_rules()$dictionary)
  expect_identical(result$time_base_utc, NA_character_)
  expect_equal(result$time_resolution_ms, 1000L)
  expect_equal(result$samples$offset_ms, c(0, 1000, 1000, 3000, 2000, NA))
  expect_true("device_time" %in% result$issues$code)
  expect_equal(prepared("mixed_clocks.zip"), list(refused = "mixed_clocks"))
})

test_that("a timer event before the first sample keeps its time", {
  blocks <- blocks_of("a.zip")
  events <- blocks$timer_events$fields
  base <- time_base(blocks)$seconds
  expect_equal(events$timestamp$values - base, c(-5, 3))
  expect_equal(events$event_type$values, c(0, 4))
  # An event alone sets no base, but it still shows which clock is used.
  only <- function(sample, lap, event) {
    values <- function(x) list(values = if (length(x) > 0) x)
    time_base(list(
      samples = list(fields = list(timestamp = values(sample))),
      laps = list(fields = list(start_time = values(lap))),
      timer_events = list(fields = list(timestamp = values(event)))
    ))
  }
  expect_equal(only(NULL, NULL, 1262736000), list(seconds = NA_real_, absolute = FALSE))
  expect_equal(only(c(NA, 30), 20, NULL), list(seconds = 20, absolute = FALSE))
  expect_equal(only(1262736000, NULL, 20), list(problem = "mixed_clocks"))
  # The time of a lap's message is no boundary, but it must be of the same clock.
  written <- blocks
  written$laps$fields$timestamp$values[1] <- 20
  expect_equal(time_base(written), list(problem = "mixed_clocks"))
  expect_equal(fit_utc(0), "1989-12-31T00:00:00Z")
  # The last second that the type can hold.
  expect_equal(fit_utc(4294967294), "2126-02-06T06:28:14Z")
})

# ---- Samples in laps ------------------------------------------------------------------

expect_places <- function(time, start, elapsed, lap, inferred, basis, near_edge) {
  expect_equal(
    sample_laps(time * 1000, start * 1000, elapsed),
    data.frame(lap = lap, inferred_lap = inferred, basis = basis, near_edge = near_edge)
  )
}

test_that("a shared boundary belongs to the later lap, exactly", {
  expect_places(
    c(0, 9, 10, 19, 20, 22), c(0, 10), c(10, 10),
    c(1L, 1L, 2L, 2L, NA, NA), c(1L, 1L, 2L, 2L, 2L, NA),
    c("exact", "exact", "exact", "exact", "adjacent", "outside"),
    c(TRUE, TRUE, TRUE, TRUE, TRUE, FALSE)
  )
})

test_that("overlaps and gaps below a second are inferred and never called exact", {
  # 0 to 5.2, 5 to 9.4, 10 to 12
  expect_places(
    c(4, 5, 9, 9.4, 10), c(0, 5, 10), c(5.2, 4.4, 2),
    c(1L, NA, 2L, NA, 3L), c(1L, 2L, 2L, 2L, 3L),
    c("exact", "rounding", "exact", "adjacent", "exact"), rep(TRUE, 5)
  )
  # Exactly one second is still rounding. Before the first lap, nothing has ended.
  expect_places(
    c(-1, 5), c(0, 5), c(6, 5), c(NA_integer_, NA), c(NA, 2L), c("adjacent", "rounding"),
    c(TRUE, TRUE)
  )
})

test_that("a larger overlap stays ambiguous, also right beside an edge", {
  # 0 to 10 and 5 to 15. Second 5 is a start and 9 is beside an end.
  expect_places(
    c(4, 5, 7, 9, 10), c(0, 5), c(10, 10), c(1L, NA, NA, NA, 2L), c(1L, NA, NA, NA, 2L),
    c("exact", "ambiguous", "ambiguous", "ambiguous", "exact"), c(TRUE, TRUE, FALSE, TRUE, TRUE)
  )
  # Three laps at 10: the first and the third share little, the first two share a lot.
  expect_places(10, c(0, 5, 10), c(10.5, 10, 5), NA_integer_, NA_integer_, "ambiguous", TRUE)
  # Both ended just now and share a lot.
  expect_places(10.5, c(0, 5), c(10, 5), NA_integer_, NA_integer_, "adjacent", TRUE)
  # Two that start together: no convention can choose.
  expect_places(0, c(0, 0), c(0.5, 0.8), NA_integer_, NA_integer_, "rounding", TRUE)
})

test_that("missing times are never guessed", {
  expect_places(
    c(NA, 3, 12), c(NA, 0, 10), c(5, NA, 5), c(NA, NA, 3L), c(NA, NA, 3L),
    c("no_time", "outside", "exact"), c(FALSE, FALSE, FALSE)
  )
  expect_equal(nrow(sample_laps(numeric(), 0, 1)), 0)
  expect_equal(sample_laps(0, numeric(), numeric())$basis, "outside")
})

# ---- Dictionary ---------------------------------------------------------------------------

test_that("every approved field has one entry, and every column one source", {
  dictionary <- load_fit_dictionary(definitions_dir, "fit/1")
  policy <- fit_rules()$policy
  store <- local_store()
  for (kind in BLOCK_KINDS) {
    domain <- dictionary$domains[[paste0("activity_", kind)]]
    sources <- unlist(lapply(domain$metrics, `[[`, "sources"), recursive = FALSE)
    paths <- c(
      vapply(sources, `[[`, "", "path"), unlist(lapply(domain$raw_only, `[[`, "paths"))
    )
    expect_false(anyDuplicated(paths) > 0)
    expect_setequal(paths, paste0(kind, ".", names(policy[[kind]]$fields)))
    for (source in sources) {
      field <- policy[[kind]]$fields[[sub("^.*[.]", "", source$path)]]
      expect_identical(source$unit, field$unit, info = source$path)
    }
    for (metric in domain$metrics) {
      if (metric$sources[[1]]$conversion == "fit_scale") {
        expect_equal(metric$canonical$unit, metric$sources[[1]]$unit, info = metric$metric)
      }
      expect_equal(metric$status, "documented")
    }
    if (kind != "timer_events") {
      table <- paste0("core_activity_", kind)
      expect_setequal(
        vapply(domain$metrics, `[[`, "", "column"),
        paste0(table, ".", setdiff(DBI::dbListFields(store$con, table), c(
          "observation_id", sub("s$", "_sequence", kind)
        )))
      )
    }
  }
})

test_that("definitions that have processed data are not edited", {
  # Change these hashes only together with a new version folder.
  expect_equal(
    definitions_sha256(definitions_dir, definition_folders("fit/1", "fit/1")),
    "b5827c7a77642ba8db8a3b8d4cbca37d4371174e0be50ad64d26c82c0dd7f7fd"
  )
})
