expect_refused <- function(text, class = "ingest_invalid_input") {
  testthat::expect_error(parse_source_json(text), class = class)
}

test_that("independent vectors give the same bytes and hashes", {
  file <- testthat::test_path("fixtures", "persistence", "serialization_vectors.json")
  vectors <- jsonlite::fromJSON(file, simplifyVector = FALSE)
  expect_length(vectors, 22)
  for (vector in vectors) {
    text <- canonical_json(parse_source_json(vector$input))
    expect_identical(enc2utf8(text), vector$expected, info = vector$name)
    expect_identical(sha256_text(text), vector$sha256, info = vector$name)
    # The stored text gives the same bytes again.
    expect_identical(canonical_json(parse_source_json(text)), text, info = vector$name)
  }
  # From FIPS 180-2, so the hash itself has an outside reference.
  abc <- "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  expect_identical(sha256_text("abc"), abc)
})

test_that("serialization does not depend on the locale", {
  code <- function(root) {
    source(file.path(root, "R", "load.R"))
    load_backend(root)
    text <- '{"b":"\\u00e9","B":1.5,"a":[]}'
    c(Sys.getlocale("LC_CTYPE"), sha256_text(canonical_json(parse_source_json(text))))
  }
  run <- function(locale) {
    callr::r(code, list(backend_root), env = c(LC_ALL = locale, SUPERSET_ENV = "test"))
  }
  plain <- run("C")
  expect_equal(plain[1], "C")
  # sha256 of {"B":1.5,"a":[],"b":"é"}.
  expected <- "15dfac17004aac3927b4819b1d2ca61440fdf201fdd220635cb8c620dbc18a9b"
  expect_equal(plain[2], expected)
  expect_equal(run("en_US.UTF-8")[2], expected)
})

test_that("undeclared UTF-8 is not read in the encoding of the computer", {
  code <- function(root) {
    source(file.path(root, "R", "load.R"))
    load_backend(root)
    # {"b":"é"} as bytes, the way a network client returns it.
    text <- rawToChar(as.raw(c(0x7b, 0x22, 0x62, 0x22, 0x3a, 0x22, 0xc3, 0xa9, 0x22, 0x7d)))
    c(Encoding(text), sha256_text(canonical_json(parse_source_json(text))))
  }
  # From a separate tool.
  expected <- c("unknown", "dcb51bee3abe167daf83b937e5033789a7b556fa153a8b9d59b09e9a53b5f77b")
  for (locale in c("C", "en_US.UTF-8")) {
    env <- c(LC_ALL = locale, SUPERSET_ENV = "test")
    expect_equal(callr::r(code, list(backend_root), env = env), expected, info = locale)
  }
})

test_that("different 17-digit numbers stay different", {
  set.seed(20300101)
  values <- stats::runif(500) * 10^sample(-12:12, 500, replace = TRUE)
  texts <- vapply(values, json_number, "")
  expect_identical(vapply(texts, jsonlite::parse_json, 1, USE.NAMES = FALSE), values)
  expect_false(json_number(0.1) == json_number(0.10000000000000002))
})

test_that("values without an exact form are refused", {
  for (value in list(NaN, Inf, -Inf, NA, NA_character_, c(1, 2), as.Date("2030-01-01"), 1i)) {
    expect_error(canonical_json(value), class = "ingest_unsupported_value")
  }
  expect_error(canonical_json(list(a = 1, a = 2)), class = "ingest_unsupported_value")
  expect_error(canonical_json(list("private text" = 1)), class = "ingest_unsupported_value")
})

test_that("malformed and lossy input is refused before parsing", {
  bad <- c(
    "", " ", "{", '{"a":1,}', '{"a":01}', '{"a":NaN}', "[1] [2]", "[1] x", "{'a':1}",
    '/* comment */ {"a":1}', '{"a":1} // comment', "\ufeff{}",
    # The parser would cut these at the null character, or write "?".
    '{"a":"x\\u0000y"}', '{"a\\u0000b":1}', '{"a":"\\ud800"}', '{"a":"\\ude00x"}',
    '{"a":"\\\\\\u0000"}'
  )
  for (text in bad) expect_refused(text)
  expect_refused(NA_character_)
  expect_refused(rawToChar(as.raw(c(0x22, 0xff, 0x22))))
  # Harmless lookalikes.
  expect_equal(parse_source_json('{"a":"\\\\u0000 http://x /* */"}')$a, "\\u0000 http://x /* */")
  expect_equal(parse_source_json('"\\ud83d\\ude00"'), "\U1F600")
})

test_that("every input limit is enforced", {
  nested <- function(depth) paste0(strrep("[", depth), strrep("]", depth))
  expect_type(parse_source_json(nested(JSON_LIMITS$page_depth)), "list")
  expect_refused(nested(JSON_LIMITS$page_depth + 1), "ingest_input_too_large")
  expect_refused(nested(200000), "ingest_input_too_large")

  digits <- function(n) sprintf("[0.%s]", strrep("1", n - 2))
  expect_type(parse_source_json(digits(JSON_LIMITS$number_chars)), "list")
  expect_refused(digits(JSON_LIMITS$number_chars + 1), "ingest_input_too_large")

  # Brackets and digits inside text do not count.
  expect_type(parse_source_json(quoted(paste0(strrep("[", 100), strrep("1", 100)))), "character")

  text <- function(bytes) quoted(strrep("x", bytes - 2))
  expect_type(parse_source_json(text(JSON_LIMITS$page_bytes)), "character")
  expect_refused(text(JSON_LIMITS$page_bytes + 1), "ingest_input_too_large")
})

test_that("record limits and repeated names are found at any depth", {
  problem <- function(text) structure_problem(parse_source_json(text))
  expect_null(problem('{"a":{"b":[{"c":1},{"c":2}]}}'))
  expect_equal(problem("[]"), "not_object")
  expect_equal(problem("5"), "not_object")
  expect_equal(problem("null"), "not_object")
  expect_equal(problem('{"a":1,"a":1}'), "repeated_names")
  expect_equal(problem('{"a":[{"b":{"c":1,"\\u0063":2}}]}'), "repeated_names")
  deep <- function(n) paste0(strrep('{"a":', n), "1", strrep("}", n))
  expect_null(problem(deep(JSON_LIMITS$record_depth)))
  expect_equal(problem(deep(JSON_LIMITS$record_depth + 1)), "too_deep")
  wide <- function(n) sprintf('{"a":[%s]}', paste(rep("1", n), collapse = ","))
  expect_null(problem(wide(JSON_LIMITS$record_members - 1)))
  expect_equal(problem(wide(JSON_LIMITS$record_members)), "too_large")
})
