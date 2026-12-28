# The stored form of the approved fields of one original file: three blocks of text, one
# each for samples, laps and timer events. Numbers stay as the device encoded them, and every
# block states how to read them. The form is specified in docs/database/fit-recordings.md.

BLOCK_FORMAT <- "fit-block/1"
BLOCK_ENCODING <- paste0(BLOCK_FORMAT, "+gzip")
BLOCK_KINDS <- c("samples", "laps", "timer_events")
# The decoder accepts at most 50,000 samples, which need about 5 MiB.
BLOCK_MAX_BYTES <- 32 * 1024^2
# Why a value is missing. `rebuilt` marks a time that was put together from a compressed header.
CELL_PROBLEMS <- c("absent", "invalid", "unreadable", "wrong_type")
# The largest number that is a value. The next one means "no measurement".
FIT_LARGEST <- c(enum = 254, uint8 = 254, uint16 = 65534, uint32 = 4294967294)

# ---- Policy -----------------------------------------------------------------------

fit_policy_file <- function(definitions_dir, version) {
  file.path(definitions_dir, "storage-policy", version, "original_file.json")
}

# The approved fields, for each kind of block.
load_fit_policy <- function(definitions_dir, version) {
  policy <- read_definition(fit_policy_file(definitions_dir, version))
  sound <- setequal(names(policy$blocks), BLOCK_KINDS) &&
    all(vapply(policy$blocks, function(block) !anyDuplicated(names(block$fields)), TRUE)) &&
    all(vapply(policy$blocks, function(b) all(vapply(b$fields, is_field_spec, TRUE)), TRUE))
  if (!sound) ingest_abort("definition_invalid")
  policy$blocks
}

is_field_spec <- function(spec) {
  whole <- function(x) is.numeric(x) && length(x) == 1 && is.finite(x) && x == floor(x) && x >= 0
  whole(spec$number) && isTRUE(spec$type %in% names(FIT_LARGEST)) &&
    if (spec$type == "enum") {
      is.null(spec$scale) && is.null(spec$offset)
    } else {
      whole(spec$scale) && spec$scale > 0 && whole(spec$offset) &&
        is.character(spec$unit) && grepl("^[A-Za-z0-9/% -]+$", spec$unit)
    }
}

# ---- Checks -----------------------------------------------------------------------

# Nothing is taken on trust, neither from the decoder nor from the database. Stops with
# `code` unless the block has exactly the fields of `spec`, and each row is explained once.
check_block <- function(block, spec, code) {
  sound <- is.list(block) && is.list(block$fields) && all(vapply(block$fields, is.list, TRUE)) &&
    is_count(block$rows) && setequal(names(block$fields), names(spec$fields)) &&
    !anyDuplicated(names(block$fields)) &&
    all(vapply(names(spec$fields), function(name) {
      is_field_sound(block$fields[[name]], spec$fields[[name]], name, block$rows)
    }, TRUE)) &&
    all(vapply(names(spec$only), function(name) {
      values <- block$fields[[name]]$values
      length(values) == block$rows && all(values %in% unlist(spec$only[[name]]))
    }, TRUE))
  if (!isTRUE(sound)) ingest_abort(code)
}

is_count <- function(x) {
  is.numeric(x) && length(x) == 1 && !is.na(x) && x >= 0 && x == floor(x)
}

is_field_sound <- function(field, spec, name, rows) {
  if (!all(names(field) %in% c(CELL_PROBLEMS, "rebuilt", "values")) ||
        !all(vapply(field[names(field) != "values"], is_run_list, TRUE, rows = rows))) {
    return(FALSE)
  }
  values <- field$values
  missing <- unlist(lapply(field[intersect(CELL_PROBLEMS, names(field))], run_rows))
  if (is.null(values)) {
    return(length(missing) == rows && !anyDuplicated(missing) && is.null(field$rebuilt))
  }
  present <- values[!is.na(values)]
  is.numeric(values) && length(values) == rows && length(present) > 0 &&
    length(missing) == rows - length(present) && all(is.na(values[missing])) &&
    all(present >= 0 & present <= FIT_LARGEST[[spec$type]] & present == floor(present)) &&
    (is.null(field$rebuilt) ||
       name == "timestamp" && !anyNA(values[run_rows(field$rebuilt)]))
}

# Rows as [first, number], in order, not touching each other and within the block.
is_run_list <- function(runs, rows) {
  if (!is.matrix(runs) || !is.numeric(runs) || ncol(runs) != 2 || nrow(runs) == 0 ||
        anyNA(runs) || any(runs < 1 | runs != floor(runs))) {
    return(FALSE)
  }
  end <- runs[, 1] + runs[, 2]
  all(runs[-1, 1] > end[-nrow(runs)]) && end[nrow(runs)] <= rows + 1
}

run_rows <- function(runs) sequence(runs[, 2], from = runs[, 1])

# ---- Text -------------------------------------------------------------------------

# One fixed text for one content: names in byte order, whole numbers in digits, no spaces.
block_text <- function(kind, block, spec) {
  fields <- vapply(names(spec$fields), function(name) {
    field <- block$fields[[name]]
    about <- spec$fields[[name]]
    parts <- c(
      vapply(field[names(field) != "values"], runs_json, ""),
      vapply(about, canonical_json, ""),
      if (!is.null(field$values)) c(values = numbers_json(field$values))
    )
    object_json(parts)
  }, "")
  object_json(c(
    fields = object_json(fields), format = canonical_json(BLOCK_FORMAT),
    kind = canonical_json(kind), message = canonical_json(spec$message),
    rows = canonical_json(block$rows)
  ))
}

object_json <- function(parts) {
  parts <- parts[order(names(parts), method = "radix")]
  paste0("{", paste0('"', names(parts), '":', parts, collapse = ","), "}")
}
numbers_json <- function(values) {
  text <- sprintf("%.0f", values)
  text[is.na(values)] <- "null"
  paste0("[", paste(text, collapse = ","), "]")
}
runs_json <- function(runs) {
  paste0("[", paste(sprintf("[%.0f,%.0f]", runs[, 1], runs[, 2]), collapse = ","), "]")
}

# The opposite of block_text(). The block describes itself, so an old one can be read
# without the policy it was made with.
parse_block <- function(text, kind) {
  damaged <- function(e) ingest_abort("block_damaged")
  block <- tryCatch(
    jsonlite::parse_json(text, simplifyVector = TRUE), error = damaged, warning = damaged
  )
  if (!is.list(block) || !identical(block$format, BLOCK_FORMAT) || !identical(block$kind, kind) ||
        !is.list(block$fields) || !all(vapply(block$fields, is.list, TRUE))) {
    ingest_abort("block_damaged")
  }
  about <- c("number", "type", "scale", "offset", "unit")
  spec <- list(
    message = block$message,
    fields = lapply(block$fields, function(field) as.list(field)[intersect(about, names(field))])
  )
  if (!all(vapply(spec$fields, is_field_spec, TRUE))) ingest_abort("block_damaged")
  block$fields <- lapply(block$fields, function(field) as.list(field)[setdiff(names(field), about)])
  check_block(block, spec, "block_damaged")
  list(rows = block$rows, fields = block$fields, spec = spec)
}

# ---- Compression --------------------------------------------------------------------

# An ordinary gzip file in memory. R's own function writes the compressed part, in a frame
# that its bounded reader does not accept, so the frame is replaced.
GZIP_START <- as.raw(c(0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255))

gzip_bytes <- function(bytes) {
  packed <- memCompress(bytes, "gzip")
  c(
    GZIP_START, packed[seq(3, length(packed) - 4)], gzip_end(bytes)
  )
}

# The last eight bytes of a gzip file: checksum and size of the content.
gzip_end <- function(bytes) {
  crc <- digest::digest(bytes, algo = "crc32", serialize = FALSE)
  crc <- strtoi(substring(crc, c(7, 5, 3, 1), c(8, 6, 4, 2)), 16L)
  as.raw(c(crc, length(bytes) %/% 256^(0:3) %% 256))
}

# At most `limit` bytes are ever unpacked. NULL if there would be more, or if the content
# is not readable. The first ten and last eight bytes must be those of gzip_bytes(), which
# finds added text, but not text hidden on purpose before a second copy of the end. That
# never becomes a value, because the caller checks the hash of the content.
gunzip_bytes <- function(packed, limit) {
  tryCatch(
    {
      input <- gzcon(rawConnection(packed))
      on.exit(close(input))
      bytes <- readBin(input, "raw", limit + 1)
      framed <- identical(utils::head(packed, 10), GZIP_START) &&
        identical(utils::tail(packed, 8), gzip_end(bytes))
      if (length(bytes) <= limit && framed) bytes
    },
    error = function(e) NULL, warning = function(w) NULL
  )
}
