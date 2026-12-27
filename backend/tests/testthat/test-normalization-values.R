convert <- function(name, value) CONVERSIONS[[name]]$fn(value)

test_that("conversions give independently calculated values", {
  # Written by hand, not with the conversion.
  expect_identical(convert("identity", 5000.5), 5000.5)
  expect_identical(convert("identity", -400), -400)
  expect_equal(convert("cm_to_m", 250), 2.5, tolerance = 1e-15)
  expect_equal(convert("cm_to_m", 9.7), 0.097, tolerance = 1e-15)
  expect_equal(convert("ms_to_s", 245), 0.245, tolerance = 1e-15)
  for (name in c("identity", "cm_to_m", "ms_to_s")) {
    expect_identical(convert(name, 0), 0)
    for (wrong in list("5", TRUE, list(1))) expect_null(convert(name, wrong))
  }
  expect_identical(convert("boolean", TRUE), 1L)
  expect_identical(convert("boolean", FALSE), 0L)
  expect_null(convert("boolean", 1))
  expect_null(convert("text", 1))
  # 1893499200 s: 2030-01-01T12:00:00Z, from the Unix command "date".
  expect_identical(convert("epoch_ms_to_utc", 1893499200000), "2030-01-01T12:00:00Z")
  expect_identical(convert("epoch_ms_to_utc", 1893499200999), "2030-01-01T12:00:00Z")
  expect_identical(convert("epoch_ms_to_utc", 0), "1970-01-01T00:00:00Z")
  for (wrong in list(-1, 0.5, Inf, NaN, 1e15, "0")) expect_null(convert("epoch_ms_to_utc", wrong))
  # Both documented forms, cut and not rounded.
  expect_identical(convert("utc_time", "2030-01-01 12:00:59"), "2030-01-01T12:00:59Z")
  expect_identical(convert("utc_time", "2030-01-01T12:00:59.999"), "2030-01-01T12:00:59Z")
  expect_identical(convert("utc_time", "2030-01-01T12:00:59Z"), "2030-01-01T12:00:59Z")
  expect_identical(convert("local_time", "2030-01-01T12:00:59.9"), "2030-01-01T12:00:59")
  wrong_times <- list(
    "2030-01-01", "2030-02-30T00:00:00", "2030-01-01T24:00:00", "2030-01-01T00:00:60", "", 5,
    "2030-01-01T12:00:00+01:00"
  )
  for (wrong in wrong_times) {
    expect_null(convert("utc_time", wrong))
    expect_null(convert("local_time", wrong))
  }
  expect_null(convert("local_time", "2030-01-01T12:00:00Z"))
  expect_identical(convert("local_date", "2028-02-29"), "2028-02-29")
  expect_null(convert("local_date", "2030-02-29"))
})

test_that("rules accept and refuse the values at their limits", {
  passes <- function(rule, value) isTRUE(VALIDATION_RULES[[rule]](value))
  expect_true(passes("not_negative", 0))
  expect_false(passes("not_negative", -1e-9))
  expect_false(passes("positive", 0))
  expect_true(passes("whole", 3))
  expect_false(passes("whole", 3.5))
  expect_false(passes("whole", 1e19))
  for (value in c(NaN, Inf, -Inf, NA)) expect_false(passes("finite", value))
  expect_true(passes("known_zone", "Europe/Paris"))
  expect_false(passes("known_zone", "Mars/Olympus"))
})

# ---- Comparing the two forms (OD-06) ----------------------------------------------

metric <- list(
  metric = "m", column = "t.c", validation = list("finite", "not_negative"), expected = FALSE,
  sources = list(
    list(operation = "detail", path = "s.x", conversion = "identity"),
    list(operation = "list", path = "x", conversion = "identity")
  )
)
form <- function(text, id, ...) {
  issues <- list(...)
  list(
    payload = parse_source_json(text), revision_id = id,
    issues = data.frame(path = as.character(names(issues)), code = as.character(unlist(issues)))
  )
}
outcome <- function(detail = NULL, list = NULL, expected = FALSE) {
  metric$expected <- expected
  sources <- Filter(Negate(is.null), base::list(detail = detail, list = list))
  found <- reconcile(metric, sources)
  c(found$value, found$status, found$reason, found$revision_id)
}

test_that("each combination of two forms has the approved result", {
  d <- function(value, ...) form(sprintf('{"s":{"x":%s}}', value), 1, ...)
  l <- function(value, ...) form(sprintf('{"x":%s}', value), 2, ...)
  none <- form("{}", 3)
  expect_equal(outcome(d("5"), l("5.0")), 5)
  expect_equal(outcome(d("5"), none), 5)
  expect_equal(outcome(none, l("5")), 5)
  expect_equal(outcome(list = l("5")), 5)
  # A real zero is a value, also against another one.
  expect_equal(outcome(d("0"), l("0")), 0)
  expect_equal(outcome(d("0"), none), 0)
  disagreement <- c("unresolved", "source_disagreement", NA)
  expect_equal(outcome(d("0"), l("5")), disagreement)
  expect_equal(outcome(d("5"), l("5.000001")), disagreement)
  # A valid value wins over a null or an invalid one, whichever form has it.
  for (bad in c("null", "-1")) {
    expect_equal(outcome(d(bad), l("5")), 5)
    expect_equal(outcome(d("5"), l(bad)), 5)
  }
  expect_equal(outcome(d("null"), l("null")), c("source_null", "null_in_source", "1"))
  expect_equal(outcome(none, l("null")), c("source_null", "null_in_source", "2"))
  # Invalid says more than null.
  expect_equal(outcome(d("null"), l("-1")), c("invalid", "not_negative", "2"))
  expect_equal(outcome(d('"5"', s.x = "number_as_text"), none), c("invalid", "number_as_text", "1"))
  expect_equal(outcome(form("{}", 1, s = "type"), none), c("invalid", "type", "1"))
  # A null parent is a null, and an absent one is absent.
  expect_equal(outcome(form('{"s":null}', 1)), c("source_null", "null_in_source", "1"))
  expect_null(outcome(none, none))
  expect_equal(outcome(none, none, expected = TRUE), c("absent", "not_in_source", NA))
  # A notice is not a problem.
  expect_equal(outcome(d("5", s.x = "provider_time_regressed")), 5)
})

# ---- Time -------------------------------------------------------------------------

zone <- function(utc, local, zone = NULL) {
  found <- zone_context(utc, local, zone)
  c(found$utc_offset_s, found$zone_basis)
}

test_that("a zone is trusted only if it agrees with the two times", {
  # Offsets from the time zone rules: Paris UTC+1, in summer +2. New York UTC-5, in summer -4.
  expect_equal(
    zone("2030-01-01T06:00:00Z", "2030-01-01T07:00:00", "Europe/Paris"), c("3600", "source_zone")
  )
  expect_equal(
    zone("2030-07-01T06:00:00Z", "2030-07-01T08:00:00", "Europe/Paris"), c("7200", "source_zone")
  )
  expect_equal(
    zone("2030-01-01T06:00:00Z", "2030-01-01T07:00:00", "America/New_York"), c("3600", "conflict")
  )
  expect_equal(zone("2030-01-01T06:00:00Z", "2030-01-01T07:00:00"), c("3600", "offset_only"))
  expect_equal(zone(NULL, "2030-01-01T07:00:00"), "none")
  expect_equal(zone(NULL, "2030-01-01T07:00:00", "Europe/Paris"), "source_zone")
  # More than a day apart is not an offset.
  expect_equal(zone("2030-01-05T06:00:00Z", "2030-01-01T07:00:00", "Europe/Paris"), "conflict")
  # Half and quarter hours.
  expect_equal(
    zone("2030-01-01T06:00:00Z", "2030-01-01T11:45:00", "Asia/Kathmandu"), c("20700", "source_zone")
  )
})

test_that("clock changes are decided by UTC and never guessed", {
  # New York 2030: clocks go forward on March 10 at 2:00, and back on November 3 at 2:00.
  ny <- "America/New_York"
  expect_equal(zone("2030-03-10T06:59:59Z", "2030-03-10T01:59:59", ny), c("-18000", "source_zone"))
  expect_equal(zone("2030-03-10T07:00:00Z", "2030-03-10T03:00:00", ny), c("-14400", "source_zone"))
  # 2:30 did not exist.
  expect_equal(zone("2030-03-10T07:30:00Z", "2030-03-10T02:30:00", ny), c("-18000", "conflict"))
  expect_equal(zone(NULL, "2030-03-10T02:30:00", ny), "conflict")
  # 1:30 occurred twice.
  expect_equal(zone("2030-11-03T05:30:00Z", "2030-11-03T01:30:00", ny), c("-14400", "source_zone"))
  expect_equal(zone("2030-11-03T06:30:00Z", "2030-11-03T01:30:00", ny), c("-18000", "source_zone"))
  # Without UTC no offset is chosen.
  expect_equal(zone(NULL, "2030-11-03T01:30:00", ny), "source_zone")
})

test_that("results do not depend on the zone of the computer", {
  before <- zone("2030-03-10T07:00:00Z", "2030-03-10T03:00:00", "America/New_York")
  for (machine in c("UTC", "Asia/Tokyo", "America/New_York", "Pacific/Apia")) {
    withr::with_timezone(machine, {
      expect_equal(zone("2030-03-10T07:00:00Z", "2030-03-10T03:00:00", "America/New_York"), before)
      expect_equal(utc_offset("2030-03-10T07:30:00Z", "2030-03-10T02:30:00"), -18000)
      expect_identical(convert("epoch_ms_to_utc", 1893499200000), "2030-01-01T12:00:00Z")
      expect_identical(convert("utc_time", "2030-03-10 02:30:00"), "2030-03-10T02:30:00Z")
      expect_identical(convert("local_time", "2030-03-10 02:30:00"), "2030-03-10T02:30:00")
    })
  }
})
