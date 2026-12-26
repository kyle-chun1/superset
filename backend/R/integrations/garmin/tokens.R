# Access tokens. A Garmin API key is exchanged for a token that lasts up to 24
# hours. There are no refresh tokens: renewal is another exchange. The token
# stays in this process's memory and is never written anywhere.

GARMIN_TOKEN_PATH <- "/personalapitoken-service/personal-api/personal-api-key/token"
GARMIN_TOKEN_LIFETIME_SECONDS <- 24 * 60 * 60
GARMIN_TOKEN_MARGIN_SECONDS <- 60 * 60
GARMIN_TOKEN_MAX_BYTES <- 16 * 1024

garmin_token_manager <- function(credentials, transport, clock = Sys.time) {
  now <- function() as.numeric(clock())
  # `refused_key` is a key Garmin has refused. It is not tried again until the
  # file changes.
  state <- new.env(parent = emptyenv())
  state$token <- state$token_key <- state$refused_key <- NULL
  state$renew_at <- -Inf

  exchange <- function() {
    key <- credentials()
    if (identical(key, state$refused_key)) {
      garmin_abort("authentication_failed", "token_exchange")
    }
    # Garmin does not say whether repeating this POST is safe, so it is never
    # retried automatically.
    requested_at <- now()
    response <- tryCatch(
      transport(
        list(
          operation = "token_exchange", method = "POST", path = GARMIN_TOKEN_PATH,
          query = list(), authorization = paste("ApiKey", key), accept = "*/*"
        ),
        retry = FALSE
      ),
      garmin_error = function(e) {
        if (e$status %in% c(401L, 403L)) {
          state$refused_key <- key
          garmin_abort("authentication_failed", "token_exchange", e$status, e$attempts)
        }
        stop(e)
      }
    )
    value <- parse_garmin_token(response)
    lifetime <- garmin_token_lifetime(value, requested_at)
    # One hour, as in Garmin's own client, but a key that is about to expire
    # gives short tokens, and those must still be usable for a while.
    margin <- min(GARMIN_TOKEN_MARGIN_SECONDS, lifetime / 10)
    state$token <- value
    state$token_key <- key
    state$renew_at <- requested_at + lifetime - margin
  }

  structure(
    class = "garmin_token_manager",
    list(
      get = function() {
        if (is.null(state$token) || now() >= state$renew_at) {
          state$token <- NULL
          exchange()
        }
        state$token
      },
      invalidate = function() {
        state$token <- NULL
        invisible()
      },
      # Garmin refused a brand new token, so another exchange would not help.
      refuse_key = function() {
        state$token <- NULL
        state$refused_key <- state$token_key
        invisible()
      }
    )
  )
}

# The body is the token itself as plain text. That comes from Garmin's official
# client, because the API document does not describe this endpoint.
parse_garmin_token <- function(response) {
  body <- response$body
  invalid <- function() garmin_abort("invalid_response", "token_exchange", response$status)
  if (length(body) == 0 || length(body) > GARMIN_TOKEN_MAX_BYTES || any(body == 0)) {
    invalid()
  }
  token <- gsub("^[ \t\r\n]+|[ \t\r\n]+$", "", rawToChar(body), useBytes = TRUE)
  # The characters RFC 6750 allows in a bearer token. JSON and HTML do not fit.
  if (!grepl("^[A-Za-z0-9._~+/-]+=*$", token, useBytes = TRUE)) {
    invalid()
  }
  token
}

# Garmin documents a maximum of 24 hours, or less if the key expires first. The
# token's own expiry claim is unverified, so it may only shorten that limit.
garmin_token_lifetime <- function(token, requested_at) {
  claimed <- garmin_token_expiry(token) - requested_at
  if (is.na(claimed)) {
    return(GARMIN_TOKEN_LIFETIME_SECONDS)
  }
  if (claimed <= 0) {
    garmin_abort("invalid_response", "token_exchange", detail = "The token has already expired.")
  }
  min(claimed, GARMIN_TOKEN_LIFETIME_SECONDS)
}

garmin_token_expiry <- function(token) {
  tryCatch(
    {
      part <- chartr("-_", "+/", strsplit(token, ".", fixed = TRUE)[[1]][2])
      padding <- strrep("=", (4 - nchar(part) %% 4) %% 4)
      claims <- jsonlite::parse_json(rawToChar(jsonlite::base64_dec(paste0(part, padding))))
      expiry <- claims[["exp"]]
      if (is.numeric(expiry) && length(expiry) == 1) expiry else NA_real_
    },
    error = function(e) NA_real_
  )
}

# Printing or inspecting a manager must not reveal what it holds.
print.garmin_token_manager <- function(x, ...) {
  cat("<garmin_token_manager>\n")
  invisible(x)
}
