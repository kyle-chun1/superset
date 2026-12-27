# Reading provider JSON without silent loss, and writing it in one fixed form.
#
# superset-json/1 is Superset's own restricted format, specified in
# docs/database/identity-and-revisions.md. It is not RFC 8785.

SERIALIZATION <- "superset-json/1"

# The adapter enforces the page size on the network too. The others are far above
# anything Garmin documents and only stop damaged or hostile input.
JSON_LIMITS <- list(
  page_bytes = 10 * 1024^2, page_depth = 32L, number_chars = 64L,
  record_depth = 12L, record_members = 2000L, text_chars = 10000L, payload_bytes = 64 * 1024
)

# Parse one answer. The parser itself is lossy in ways that would go unnoticed: it
# cuts text at \u0000, replaces half of a surrogate pair by "?", ignores comments,
# and turns integers beyond 64 bits into rounded numbers. The first three are
# refused here. The last cannot become an identifier, see garmin_id().
#
# Repeated names survive parsing, and structure_problem() finds them.
parse_source_json <- function(text) {
  if (!is.character(text) || length(text) != 1 || is.na(text) || !validUTF8(text)) {
    ingest_abort("invalid_input")
  }
  # Otherwise undeclared UTF-8 would be read in the computer's own encoding.
  Encoding(text) <- "UTF-8"
  if (nchar(text, "bytes") > JSON_LIMITS$page_bytes) {
    ingest_abort("input_too_large")
  }
  escapes <- gsub("\\\\[^u]", "", text, perl = TRUE)
  escapes <- gsub(
    "\\\\u[dD][89abAB][0-9a-fA-F]{2}\\\\u[dD][c-fC-F][0-9a-fA-F]{2}", "", escapes, perl = TRUE
  )
  outside <- gsub('"(?:[^"\\\\]++|\\\\.)*+"', '""', text, perl = TRUE)
  if (grepl("\\\\u(0000|[dD][89a-fA-F])", escapes, perl = TRUE) ||
        grepl("/", outside, fixed = TRUE)) {
    ingest_abort("invalid_input")
  }
  bytes <- charToRaw(outside)
  depth <- cumsum(bytes %in% charToRaw("[{")) - cumsum(bytes %in% charToRaw("]}"))
  long_number <- sprintf("[-+.eE0-9]{%d}", JSON_LIMITS$number_chars + 1L)
  if (any(depth > JSON_LIMITS$page_depth) || grepl(long_number, outside)) {
    ingest_abort("input_too_large")
  }
  fail <- function(condition) ingest_abort("invalid_input")
  tryCatch(
    jsonlite::parse_json(text, simplifyVector = FALSE, bigint_as_char = TRUE),
    error = fail, warning = fail
  )
}

is_json_object <- function(value) is.list(value) && !is.null(names(value))

# The first reason why a record cannot be trusted as a whole, or NULL.
structure_problem <- function(record) {
  if (!is_json_object(record)) {
    return("not_object")
  }
  seen <- new.env(parent = emptyenv())
  seen$members <- 0L
  visit <- function(value, depth) {
    seen$members <- seen$members + length(value)
    if (depth > JSON_LIMITS$record_depth) return("too_deep")
    if (seen$members > JSON_LIMITS$record_members) return("too_large")
    if (anyDuplicated(names(value))) return("repeated_names")
    for (child in value) {
      problem <- if (is.list(child)) visit(child, depth + 1L)
      if (!is.null(problem)) return(problem)
    }
    NULL
  }
  visit(record, 1L)
}

canonical_json <- function(value) {
  if (is.null(value)) {
    return("null")
  }
  if (is.list(value)) {
    items <- vapply(value, canonical_json, "", USE.NAMES = FALSE)
    if (!is_json_object(value)) {
      return(paste0("[", paste(items, collapse = ","), "]"))
    }
    keys <- names(value)
    if (anyDuplicated(keys) || !all(grepl("^[A-Za-z0-9_.]+$", keys))) {
      ingest_abort("unsupported_value")
    }
    # "radix" sorts by bytes, whatever the locale.
    sorted <- order(keys, method = "radix")
    pairs <- if (length(keys) > 0) paste0('"', keys[sorted], '":', items[sorted])
    return(paste0("{", paste(pairs, collapse = ","), "}"))
  }
  if (length(value) != 1 || is.na(value) || is.object(value)) {
    ingest_abort("unsupported_value")
  }
  switch(typeof(value),
    character = json_text(value),
    logical = if (value) "true" else "false",
    integer = ,
    double = json_number(as.double(value)),
    ingest_abort("unsupported_value")
  )
}

# The shortest of 15, 16 or 17 significant digits that reads back to the same
# number. It is read back with the JSON parser, because as.numeric() does not
# restore every 17-digit number exactly.
json_number <- function(value) {
  if (!is.finite(value)) {
    ingest_abort("unsupported_value")
  }
  if (value == 0) {
    return("0")
  }
  for (digits in 15:17) {
    text <- sprintf("%.*g", digits, value)
    if (jsonlite::parse_json(text) == value) {
      return(text)
    }
  }
  ingest_abort("unsupported_value")
}

JSON_ESCAPES <- c("\b" = "\\b", "\f" = "\\f", "\n" = "\\n", "\r" = "\\r", "\t" = "\\t")

json_text <- function(value) {
  if (!validUTF8(value)) {
    ingest_abort("unsupported_value")
  }
  value <- gsub("\\", "\\\\", enc2utf8(value), fixed = TRUE)
  value <- gsub('"', '\\"', value, fixed = TRUE)
  if (grepl("[\\x01-\\x1f]", value, perl = TRUE)) {
    for (code in 1:31) {
      control <- rawToChar(as.raw(code))
      escape <- JSON_ESCAPES[control]
      if (is.na(escape)) escape <- sprintf("\\u%04x", code)
      value <- gsub(control, escape, value, fixed = TRUE)
    }
  }
  paste0('"', value, '"')
}

sha256_text <- function(text) {
  paste0(openssl::sha256(charToRaw(enc2utf8(text))))
}
