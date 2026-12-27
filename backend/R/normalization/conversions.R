# Everything a dictionary may name. Definitions hold names only, never formulas.

UNITS <- c(
  "m", "s", "m/s", "bpm", "steps/min", "W", "kcal", "kg", "min", "count", "garmin_scale",
  "UTC", "local time", "local date", "IANA zone"
)
SOURCE_UNITS <- c(UNITS, "cm", "ms", "ms since 1970")

# Each takes a stored value and returns the canonical one, or NULL if the value has
# the wrong type or shape. `from` and `to` are units. NA means: any, and the same.
CONVERSIONS <- list(
  identity = list(from = NA, to = NA, fn = function(x) if (is.numeric(x)) as.double(x)),
  cm_to_m = list(from = "cm", to = "m", fn = function(x) if (is.numeric(x)) x / 100),
  ms_to_s = list(from = "ms", to = "s", fn = function(x) if (is.numeric(x)) x / 1000),
  boolean = list(from = NA, to = NA, fn = function(x) if (is.logical(x)) as.integer(x)),
  text = list(from = NA, to = NA, fn = function(x) if (is.character(x)) x),
  local_time = list(from = "local time", to = "local time", fn = function(x) {
    time <- strict_time(x)
    if (!is.na(time)) time
  }),
  local_date = list(from = "local date", to = "local date", fn = function(x) {
    if (is_calendar_date(x)) x
  }),
  utc_time = list(from = "UTC", to = "UTC", fn = function(x) {
    time <- strict_time(without_z(x))
    if (!is.na(time)) paste0(time, "Z")
  }),
  # Cut to the second, like every other time.
  epoch_ms_to_utc = list(from = "ms since 1970", to = "UTC", fn = function(x) {
    if (is.numeric(x) && is.finite(x) && x == floor(x) && x >= 0 && x < LATEST_EPOCH_MS) {
      time <- as.POSIXct(floor(x / 1000), origin = "1970-01-01", tz = "UTC")
      format(time, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
    }
  })
)
# The year 10000, where the text form would no longer have four digits.
LATEST_EPOCH_MS <- 253402300800000

# Checks on a converted value. The name is also the reason code when one fails.
VALIDATION_RULES <- list(
  finite = function(x) is.finite(x),
  not_negative = function(x) x >= 0,
  positive = function(x) x > 0,
  # Up to the largest number that a double counts exactly.
  whole = function(x) x == floor(x) && abs(x) < 2^53,
  not_empty = function(x) nzchar(x),
  known_zone = function(x) x %in% OlsonNames()
)
