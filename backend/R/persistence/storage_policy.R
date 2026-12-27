# The storage allowlist: which fields of a record may be kept, by full path.
# The owner approves every version. Files are in definitions/storage-policy/.

STORAGE_TYPES <- c("id", "text", "number", "boolean", "text-or-number")
NUMBER_TEXT <- "^-?[0-9]+([.][0-9]+)?([eE][-+]?[0-9]+)?$"
NUMBER_TEXT_CHARS <- 32L
# A field for a date or time may hold a wrong one, which helps to find out what
# happened, but never words or other numbers such as coordinates. The second form is
# milliseconds since 1970.
TIME_FIELDS <- "(Date|TimeStamp|(GMT|Gmt|Local))$"
TIME_TEXT <- paste0(
  "^[0-9]{4}[-/][0-9]{1,2}[-/][0-9]{1,2}([T ][0-9:]{1,8}([.][0-9]{1,9})?(Z|[-+][0-9:]{2,6})?)?$",
  "|^[0-9]{10,13}$"
)

# Returns, for each operation, the types named by path and the parent paths.
load_storage_policy <- function(definitions_dir, version) {
  dir <- file.path(definitions_dir, "storage-policy", version, "garmin")
  files <- sort(list.files(dir, pattern = "[.]json$", full.names = TRUE), method = "radix")
  if (!grepl("^[0-9]+$", version) || length(files) == 0) {
    ingest_abort("definition_invalid")
  }
  policy <- lapply(files, function(file) {
    fields <- unlist(lapply(read_definition(file)$fields, `[[`, "paths"))
    named <- all(grepl("^[A-Za-z][A-Za-z0-9_]*([.][A-Za-z][A-Za-z0-9_]*)*$", names(fields)))
    parents <- unique(unlist(lapply(names(fields), parent_paths)))
    if (!named || !all(fields %in% STORAGE_TYPES) || anyDuplicated(names(fields)) ||
          any(parents %in% names(fields))) {
      ingest_abort("definition_invalid")
    }
    list(fields = fields, parents = parents)
  })
  stats::setNames(policy, sub("[.]json$", "", basename(files)))
}

read_definition <- function(file) {
  tryCatch(
    jsonlite::parse_json(paste(readLines(file, encoding = "UTF-8"), collapse = "\n")),
    error = function(e) ingest_abort("definition_invalid")
  )
}

# "a.b.c" gives "a" and "a.b".
parent_paths <- function(path) {
  parts <- strsplit(path, ".", fixed = TRUE)[[1]]
  vapply(seq_len(length(parts) - 1), function(n) paste(parts[seq_len(n)], collapse = "."), "")
}

# Keep only listed paths with a permitted type. Everything else is dropped, and
# only the number of unlisted fields is reported, never their names. A null is
# kept, also in place of a listed parent, because it differs from an absent field.
filter_record <- function(record, allowed) {
  report <- new.env(parent = emptyenv())
  report$unlisted <- 0L
  report$issues <- no_issues()
  note <- function(path, code) report$issues <- rbind(report$issues, issue(path, code))

  visit <- function(object, prefix) {
    kept <- list()
    for (index in seq_along(object)) {
      name <- names(object)[index]
      path <- paste0(prefix, name)
      value <- object[[index]]
      type <- allowed$fields[path]
      # A dot inside a name could imitate a path.
      if (grepl(".", name, fixed = TRUE) || (is.na(type) && !path %in% allowed$parents)) {
        report$unlisted <- report$unlisted + 1L
        next
      }
      if (!is.null(value) && is.na(type)) {
        if (!is_json_object(value)) {
          note(path, "type")
          next
        }
        value <- visit(value, paste0(path, "."))
      } else if (!is.null(value)) {
        checked <- permitted_value(value, type)
        if (is.character(checked$value) && grepl(TIME_FIELDS, path) &&
              !grepl(TIME_TEXT, checked$value)) {
          checked <- list(value = NULL, issue = "type")
        }
        if (!is.null(checked$issue)) note(path, checked$issue)
        if (is.null(checked$value)) next
        value <- checked$value
      }
      kept[name] <- list(value)
    }
    if (length(kept) == 0) stats::setNames(list(), character()) else kept
  }
  payload <- visit(record, "")
  list(payload = payload, unlisted = report$unlisted, issues = report$issues)
}

# A value of the wrong type could hold anything, so it is dropped and only the
# problem is noted. One exception is harmless and can be repaired later: a number
# written as text.
permitted_value <- function(value, type) {
  refuse <- function(code) list(value = NULL, issue = code)
  if (is.list(value)) {
    return(refuse("type"))
  }
  number <- function() {
    if (is.numeric(value)) {
      if (is.finite(value)) list(value = value) else refuse("not_finite")
    } else if (is.character(value) && nchar(value) <= NUMBER_TEXT_CHARS &&
                 grepl(NUMBER_TEXT, value)) {
      list(value = value, issue = "number_as_text")
    } else {
      refuse("type")
    }
  }
  text <- function() {
    if (!is.character(value)) {
      refuse("type")
    } else if (nchar(value) > JSON_LIMITS$text_chars) {
      refuse("too_long")
    } else {
      list(value = value)
    }
  }
  switch(type,
    id = if (is.na(garmin_id(value))) refuse("type") else list(value = garmin_id(value)),
    text = text(),
    number = number(),
    "text-or-number" = if (is.character(value)) text() else number(),
    boolean = if (is.logical(value)) list(value = value) else refuse("type")
  )
}

no_issues <- function() data.frame(path = character(), code = character())
issue <- function(path, code) data.frame(path = path, code = code)
