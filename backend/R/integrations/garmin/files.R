# Original activity files. Garmin's OpenAPI document 1.0.0 describes this one operation:
# a GET that answers with application/x-zip-compressed. It says nothing about the size or
# the contents, so both are treated as unknown.

GARMIN_FILE_PATH <- "/download-service/files/activity/%s"
# Garmin's identifiers are signed 64-bit integers, so they have at most 19 digits.
GARMIN_FILE_ID <- "^[1-9][0-9]{0,18}$"
GARMIN_FILE_TIMEOUT_SECONDS <- 180

# Send one original file to `sink` (see garmin_send). This adapter writes no file itself. The
# identifier must be text: a number could have lost digits before it arrived here.
garmin_download_file <- function(client, activity_id, sink) {
  if (!is_file_id(activity_id)) {
    garmin_invalid("activity_file", "The activity identifier is not a positive whole number.")
  }
  client$download(
    "activity_file", sprintf(GARMIN_FILE_PATH, activity_id), sink, GARMIN_FILE_TIMEOUT_SECONDS
  )
}

is_file_id <- function(id) {
  is.character(id) && length(id) == 1 && !is.na(id) && grepl(GARMIN_FILE_ID, id)
}
