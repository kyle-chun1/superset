# What the owner has deleted or removed from history, as a hash in a small file beside the database.
# Somebody who changes the tables with SQL, or puts an older database in place, does not change this
# file. Before anything depends on the list of deletions, three things have to agree:
#
# - the rows in the database,
# - this file: the number of the newest ledger, a hash of the rows, and the hash of the ledger file,
# - the newest ledger file on the backup disk.
#
# A change is announced in the file before it is committed, so an interruption at any point leaves
# either the old state, the announced one, or something that nobody has approved.
#
# The file is not signed. Whoever can write all three as the owner can also replace all three.

ANCHOR_FORMAT <- "superset-directives/1"
anchor_file <- function(path) paste0(path, ".directives")

# The same text for the same directives, whether they come from the database or from a ledger.
directives_sha256 <- function(parts) {
  lines <- unlist(lapply(names(DIRECTIVE_COLUMNS), function(part) {
    rows <- parts[[part]]
    if (!is.data.frame(rows) || nrow(rows) == 0) {
      return(NULL)
    }
    columns <- lapply(rows[DIRECTIVE_COLUMNS[[part]]], as.character)
    vapply(seq_len(nrow(rows)), function(row) {
      as.character(jsonlite::toJSON(c(part, vapply(columns, `[`, "", row, USE.NAMES = FALSE)),
                                    na = "null"))
    }, "")
  }))
  lines <- sort(c(character(), lines), method = "radix")
  sha256_text(paste(c("directives", lines), collapse = "\n"))
}
DIRECTIVE_COLUMNS <- list(
  deletions = c("deletion_id", "cause", "requested_at", "generation"),
  suppressions = c("source_key", "domain", "identity_key", "deletion_id"),
  redactions = c("deletion_id", "operation", "field_path", "privacy_policy")
)

# A row whose source is gone stays in the list, and makes the hash another one.
stored_directives <- function(con) {
  if (!DBI::dbExistsTable(con, "meta_redactions")) {
    return(list())
  }
  list(
    deletions = db_query(
      con, "SELECT deletion_id, cause, requested_at, generation FROM meta_deletions"
    ),
    suppressions = db_query(con, "
      SELECT source_key, domain, identity_key, deletion_id FROM meta_deletion_suppressions
      LEFT JOIN meta_sources USING (source_id)"),
    redactions = db_query(
      con, "SELECT deletion_id, operation, field_path, privacy_policy FROM meta_redactions"
    )
  )
}

# The state of the database in the form of the file.
directives_state <- function(con) {
  known <- DBI::dbExistsTable(con, "meta_ledger_generations")
  list(
    generation = if (known) {
      db_query(con, "SELECT coalesce(max(generation), 0) AS n FROM meta_ledger_generations")$n
    } else {
      0
    },
    directives = directives_sha256(stored_directives(con)),
    ledger = ledger_head(con)[c("generation", "sha256")]
  )
}

# NULL if there is no file. One that is not as it should be is list(damaged = TRUE).
read_anchor <- function(path) {
  file <- anchor_file(path)
  # A link to nothing is not the same as no file.
  if (!file.exists(file) && Sys.readlink(file) %in% c("", NA)) {
    return(NULL)
  }
  found <- if (is_plain_file(file)) {
    tryCatch(jsonlite::fromJSON(file), error = function(e) NULL, warning = function(w) NULL)
  }
  hash <- function(x) is.character(x) && length(x) == 1 && grepl("^[0-9a-f]{64}$", x)
  state <- function(x) is.list(x) && is_count(x$generation) && hash(x$directives)
  ledger <- function(x) {
    is.list(x) && is_count(x$generation) && (x$generation == 0 || hash(x$sha256))
  }
  sound <- is.list(found) && identical(found$format, ANCHOR_FORMAT) && state(found) &&
    ledger(found$ledger) && (is.null(found$announced) || state(found$announced)) &&
    (is.null(found$sending) || ledger(found$sending))
  if (sound) found else list(damaged = TRUE)
}

write_anchor <- function(path, anchor) {
  fields <- c("generation", "directives", "ledger", "announced", "sending")
  value <- c(list(format = ANCHOR_FORMAT), anchor[intersect(fields, names(anchor))])
  write_private_json(Filter(Negate(is.null), value), anchor_file(path))
}

same_directives <- function(one, other) {
  isTRUE(one$generation == other$generation) && identical(one$directives, other$directives)
}
same_ledger <- function(one, other) {
  isTRUE(one$generation == other$generation) &&
    (one$generation == 0 || identical(one$sha256, other$sha256))
}

# A database that never had a place for backups, a deletion or a ledger needs no file.
nothing_recorded <- function(con, state = directives_state(con)) {
  state$generation == 0 && identical(state$directives, directives_sha256(list())) &&
    is.na(get_metadata(con, "backup_destination"))
}

# Does the database agree with the file? NULL if so, or else the code of an error.
anchor_problem <- function(con, path = database_file(con)) {
  state <- directives_state(con)
  anchor <- read_anchor(path)
  if (is.null(anchor) && nothing_recorded(con, state)) {
    return(NULL)
  }
  if (is.null(anchor) || isTRUE(anchor$damaged)) {
    return("ledger_unproven")
  }
  here <- same_directives(state, anchor)
  if (!is.null(anchor$announced) || !is.null(anchor$sending)) {
    possible <- here || same_directives(state, anchor$announced)
    return(if (possible) "ledger_pending" else "ledger_inconsistent")
  }
  if (!here || !same_ledger(state$ledger, anchor$ledger)) "ledger_inconsistent"
}

# The same, and the backup disk has exactly the newest ledger.
ledger_problem <- function(con, dir) {
  problem <- anchor_problem(con)
  if (!is.null(problem)) {
    return(problem)
  }
  state <- directives_state(con)
  head <- state$ledger
  outside <- max(0, ledger_files(dir)) == head$generation && state$generation == head$generation &&
    (head$generation == 0 || ledger_file_intact(dir, head$generation, head$sha256))
  if (!outside) "ledger_inconsistent"
}

# Call at the end of the transaction that changes directives or adds a generation.
announce_directives <- function(con) {
  path <- database_file(con)
  anchor <- read_anchor(path)
  if (is.null(anchor)) {
    anchor <- list(
      generation = 0, directives = directives_sha256(list()), ledger = list(generation = 0)
    )
  }
  anchor$announced <- directives_state(con)[c("generation", "directives")]
  write_anchor(path, anchor)
}

# Before the encrypted ledger gets its name.
announce_ledger <- function(con, generation, sha256) {
  path <- database_file(con)
  anchor <- read_anchor(path)
  anchor$sending <- list(generation = generation, sha256 = sha256)
  write_anchor(path, anchor)
}

# Bring the file up to what was committed, and stop if the two do not fit. With `abandon`, a
# deletion that was announced and never committed is forgotten: the owner has to ask for it again.
# Returns TRUE if that happened.
settle_anchor <- function(con, dir, abandon = FALSE) {
  path <- database_file(con)
  anchor <- read_anchor(path)
  state <- directives_state(con)
  if (is.null(anchor) && nothing_recorded(con, state)) {
    return(FALSE)
  }
  if (is.null(anchor) || isTRUE(anchor$damaged)) maintenance_abort("ledger_unproven")
  before <- anchor
  forgotten <- FALSE
  if (!is.null(anchor$announced)) {
    if (same_directives(state, anchor$announced)) {
      anchor[c("generation", "directives")] <- anchor$announced[c("generation", "directives")]
    } else if (same_directives(state, anchor) &&
                 max(0, ledger_files(dir)) < anchor$announced$generation) {
      forgotten <- !identical(anchor$announced$directives, anchor$directives)
      if (forgotten && !abandon) maintenance_abort("ledger_pending")
    } else {
      maintenance_abort("ledger_inconsistent")
    }
    anchor$announced <- NULL
  }
  if (!same_directives(state, anchor)) maintenance_abort("ledger_inconsistent")
  if (!is.null(anchor$sending) && same_ledger(state$ledger, anchor$sending)) {
    anchor$ledger <- anchor$sending
    anchor$sending <- NULL
  }
  if (!same_ledger(state$ledger, anchor$ledger)) maintenance_abort("ledger_inconsistent")
  if (!identical(anchor, before)) write_anchor(path, anchor)
  forgotten
}

# The file is lost or damaged. Only the newest ledger itself can say what belongs there, and only
# the owner can open it. A ledger can be written by anybody who has the public keys, so without a
# confirmation this shows the receipt, for the owner to compare with the one that was kept. A file
# that can be read is never replaced: if it contradicts the database, one of them is wrong.
verify_ledger <- function(con, dir, identity, source_root, confirmation = NULL) {
  identity_recipient(identity, source_root)
  problem <- anchor_problem(con)
  if (!is.null(problem) && problem != "ledger_unproven") maintenance_abort(problem)
  if (nrow(open_deletions(con)) > 0) maintenance_abort("privacy_pending")
  state <- directives_state(con)
  ledger <- read_newest_ledger(
    dir, identity, c(state$generation, list_backups(dir)$ledger_generation)
  )
  if (ledger$generation != state$generation || !same_ledger(ledger, state$ledger) ||
        !identical(directives_sha256(ledger), state$directives)) {
    maintenance_abort("ledger_inconsistent")
  }
  count <- function(part) max(0, nrow(ledger[[part]]))
  preview <- with_confirmation(con, list(
    kind = "verification", ledger_receipt = ledger_receipt(state$ledger),
    counts = list(deleted_items = count("suppressions"), removed_fields = count("redactions"))
  ), state)
  if (is.null(problem)) {
    return(list(done = TRUE, ledger_receipt = preview$ledger_receipt))
  }
  if (is.null(confirmation)) {
    return(preview)
  }
  require_confirmation(preview, confirmation)
  write_anchor(database_file(con), state)
  list(done = TRUE, ledger_receipt = preview$ledger_receipt)
}

# ---- The receipt -----------------------------------------------------------------------

# For the owner to keep with the identities. If the computer is lost, it is the only thing that can
# say which ledger was the newest, and that it is the one that was written.
ledger_receipt <- function(ledger) {
  if (ledger$generation == 0) {
    "0"
  } else {
    sprintf("%d-%s", as.integer(ledger$generation), substr(ledger$sha256, 1, 16))
  }
}

# Returns list(generation, code), or stops.
parse_receipt <- function(text) {
  if (!is.character(text) || length(text) != 1 ||
        !grepl("^(0|[1-9][0-9]{0,7}-[0-9a-f]{16})$", text)) {
    maintenance_abort("receipt_invalid")
  }
  parts <- strsplit(text, "-", fixed = TRUE)[[1]]
  list(generation = as.integer(parts[1]), code = c(parts, NA)[2])
}
fits_receipt <- function(ledger, receipt) {
  ledger$generation == receipt$generation &&
    (receipt$generation == 0 || startsWith(ledger$sha256, receipt$code))
}
