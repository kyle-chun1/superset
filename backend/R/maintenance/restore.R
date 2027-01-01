# Restoration. Nothing touches the active database before everything else has succeeded:
#
# 1. Decrypt into a private folder and accept only what the format allows.
# 2. Check the copy completely, and bring its schema up to date.
# 3. Find the newest ledger and apply every deletion and redaction in it.
# 4. Take over what protects the provider: counted requests, pauses, refusals.
# 5. Check again. Show the owner what would happen.
# 6. After the confirmation: exchange the files, but only if the replaced database is still exactly
#    what the owner has seen. A journal makes an interrupted exchange continue. The replaced
#    database stays beside the new one.

RESTORE_PLAN <- "plan.json"
restore_folder <- function(path) paste0(path, ".restore")

# Hold the lock without opening the database, which may be damaged or gone.
with_restore_lock <- function(path, fn) {
  release <- take_process_lock(paste0(path, ".sync-lock"))
  if (is.null(release)) maintenance_abort("busy")
  on.exit(release())
  clean_maintenance_folders(path)
  fn()
}

# Steps 1 to 5. `receipt` is needed only if the active database cannot say which ledger is the
# newest.
prepare_restore <- function(config, backup, source_root, rules, migrations_dir, identity, name,
                            receipt = NULL) {
  recipient <- identity_recipient(identity, source_root)
  with_restore_lock(config$db_path, function() {
    if (identical(read_suspension(config$db_path)$reason, "restoring")) {
      maintenance_abort("suspended")
    }
    active <- active_state(config)
    place <- NULL
    dir <- with_active(config, active, function(con) {
      dir <- open_destination(con, config, backup, source_root)
      place <<- restored_place(con, config, backup, dir)
      dir
    })
    folder <- restore_folder(config$db_path)
    unlink(folder, recursive = TRUE)
    old <- Sys.umask("077")
    on.exit(Sys.umask(old))
    if (!dir.create(folder, mode = "0700")) maintenance_abort("tool_failed")
    ready <- FALSE
    on.exit(if (!ready) unlink(folder, recursive = TRUE), add = TRUE)

    staged <- stage_backup(
      folder, dir, config, rules, migrations_dir, identity, name, active, receipt
    )
    with_staged(staged$file, function(con) {
      take_over_safety_state(con, config, active)
      # The backup can be from before another disk or other keys.
      pin_destination(con, place)
    })
    unfinished <- read_anchor(config$db_path)$announced
    plan <- list(
      backup = name, backup_created_at = staged$manifest$created_at,
      ledger_generation = staged$ledger, directives = staged$directives,
      rows = staged$rows, active = active$summary, recipient = recipient,
      # One that began in a database that cannot be read now. It has to be asked for again.
      unfinished_deletion_lost = !is.null(unfinished) &&
        !same_directives(unfinished, staged$directives_state),
      directives_state = staged$directives_state,
      staged_sha256 = file_sha256(staged$file), fingerprint = active$fingerprint, place = place
    )
    # Nothing that could be read has approved them, so the owner has to look at them.
    if (!active$readable) plan$approved_keys <- backup$recipients
    plan$confirmation <- substr(sha256_text(paste(
      "restoration", plan$staged_sha256, plan$fingerprint, place$volume, place$recipients
    )), 1, 12)
    write_private_json(plan, file.path(folder, RESTORE_PLAN))
    ready <- TRUE
    plan
  })
}

# What the active database knows, as far as it can be trusted. A damaged one is used for nothing.
# `path` is another one while the files are exchanged.
active_state <- function(config, path = config$db_path) {
  content <- function() {
    files <- paste0(path, c("", "-wal"))
    # Opening alone can leave an empty second file.
    paste(vapply(files[file.size(files) %in% c(0, NA) == FALSE], file_sha256, ""), collapse = " ")
  }
  none <- list(
    readable = FALSE, ledger = NA_integer_, sha256 = NA_character_,
    fingerprint = if (file.exists(path)) paste("unreadable", content()) else "missing",
    summary = list(state = if (file.exists(path)) "unreadable" else "missing")
  )
  if (!file.exists(path)) {
    return(none)
  }
  # Only damage makes it unreadable. Everything else, such as an unfinished deletion or a database
  # of another environment, stops the restoration, because the database still knows something.
  tryCatch(
    with_database(path, suspended_too = TRUE, function(con) {
      if (!DBI::dbExistsTable(con, "app_metadata") || !structure_sound(con)) {
        return(none)
      }
      assert_environment(con, config$environment)
      head <- ledger_head(con)
      if (DBI::dbExistsTable(con, "meta_ledger_generations") && nrow(open_deletions(con)) > 0) {
        maintenance_abort("privacy_pending")
      }
      # A database whose list of deletions was changed, or an older one that somebody has put here,
      # says nothing that can be relied on.
      problem <- anchor_problem(con, config$db_path)
      if (!is.null(problem)) maintenance_abort(problem)
      count <- function(table) {
        if (DBI::dbExistsTable(con, table)) {
          db_query(con, sprintf("SELECT count(*) AS n FROM %s", table))$n
        } else {
          0
        }
      }
      summary <- list(
        state = "readable", revisions = count("raw_record_revisions"),
        observations = count("core_observations")
      )
      list(
        readable = TRUE, ledger = head$generation, sha256 = head$sha256, summary = summary,
        directives = directives_state(con)$directives, fingerprint = restore_fingerprint(con)
      )
    }),
    error = function(e) {
      if (!says_damaged(e)) stop(e)
      # A copy that somebody has put there can be whole, and only lack the mode.
      if (has_open_deletion(path)) maintenance_abort("privacy_pending")
      none
    }
  )
}

# Whether the file itself can be read. A reference to something missing does not change what the
# database knows about deletions, pauses and requests.
structure_sound <- function(con) {
  identical(DBI::dbGetQuery(con, "PRAGMA integrity_check")[[1]], "ok")
}

has_open_deletion <- function(path) {
  tryCatch(
    with_snapshot(path, function(con) structure_sound(con) && nrow(open_deletions(con)) > 0),
    error = function(e) FALSE
  )
}

with_active <- function(config, active, fn) {
  if (active$readable) {
    with_database(config$db_path, suspended_too = TRUE, fn)
  } else {
    fn(NULL)
  }
}

# Another text after any change of what protects the owner and the provider, also of a single value
# in a row that stays: directives, ledgers, backups, requests, pauses, authorizations, ownership. Of
# the observations it has the numbers and the newest ones, because the replaced database keeps them.
SAFETY_TABLES <- c(
  "app_metadata", "schema_migrations", "meta_deletions", "meta_deletion_suppressions",
  "meta_redactions", "meta_redacted_revisions", "meta_ledger_generations", "meta_backups",
  "meta_restore_tests", "meta_stage_authorizations", "sync_coordinator", "sync_requests",
  "sync_runs"
)
restore_fingerprint <- function(con) {
  there <- intersect(SAFETY_TABLES, DBI::dbListTables(con))
  sha256_text(paste(c(data_state(con), vapply(there, function(table) {
    table_sha256(con, table)
  }, "")), collapse = " "))
}

# Every value with its type, in an order that does not depend on how the rows were added.
table_sha256 <- function(con, table) {
  columns <- DBI::dbQuoteIdentifier(con, DBI::dbListFields(con, table))
  values <- paste(sprintf("quote(%s)", columns), collapse = " || ',' || ")
  rows <- DBI::dbGetQuery(con, sprintf(
    "SELECT %s AS line FROM %s", values, DBI::dbQuoteIdentifier(con, table)
  ))$line
  rows <- sort(c(character(), rows), method = "radix")
  sha256_text(paste(c(table, columns, rows), collapse = "\n"))
}

# Another text after new data. An interrupted check goes on only if it is the same.
data_state <- function(con) {
  newest <- function(table, column) {
    if (DBI::dbExistsTable(con, table)) {
      db_query(con, sprintf("SELECT count(*) AS n, max(%s) AS last FROM %s", column, table))
    }
  }
  state <- list(
    applied_migrations(con)$checksum, get_metadata(con, "instance"),
    newest("raw_record_revisions", "raw_revision_id"),
    newest("core_observation_versions", "observation_version_id"),
    newest("raw_sample_blocks", "raw_revision_id"), newest("raw_validations", "raw_validation_id"),
    newest("meta_deletions", "completed_at"), newest("meta_ledger_generations", "generation"),
    newest("sync_requests", "request_id"), newest("sync_runs", "run_id")
  )
  sha256_text(as.character(jsonlite::toJSON(state, digits = NA)))
}

with_staged <- function(file, fn) {
  # `create` also turns on the WAL mode, which a copy does not have.
  with_database(file, create = TRUE, suspended_too = TRUE, function(con) {
    result <- fn(con)
    # So that everything is in the one file that is exchanged.
    DBI::dbGetQuery(con, "PRAGMA wal_checkpoint(TRUNCATE)")
    result
  })
}

# Steps 1 to 3, also for a restore test.
stage_backup <- function(folder, dir, config, rules, migrations_dir, identity, name, active,
                         receipt = NULL) {
  about <- find_backup(dir, name)
  # The encrypted file, the copy, and the copy that cleaning makes.
  require_space(folder, 3 * about$bytes)
  if (!backup_intact(dir, about)) maintenance_abort("backup_damaged")
  text <- decrypt_stream(
    identity, file.path(dir, paste0(about$name, ".age")),
    function(input) read_archive(input, folder, free_bytes(folder) - SPACE_RESERVE)
  )
  file <- file.path(folder, ARCHIVE_DATABASE)
  Sys.chmod(file, "600")
  manifest <- check_manifest(text, file, about, config, migrations_dir)
  if (!active$readable) {
    if (is.null(receipt)) maintenance_abort("ledger_expected")
    receipt <- parse_receipt(receipt)
    active$ledger <- receipt$generation
  }
  ledger <- read_newest_ledger(
    dir, identity, c(active$ledger, manifest$ledger$generation, list_backups(dir)$ledger_generation)
  )
  check_ledger_agrees(ledger, active, manifest)
  check_ledger_content(ledger, active, receipt, read_anchor(config$db_path))
  result <- with_staged(file, function(con) {
    assert_environment(con, config$environment)
    migrate_database(con, migrations_dir, checkpoint = NULL)
    directives <- apply_ledger(con, rules, ledger)
    check_integrity(con)
    state <- directives_state(con)
    if (state$generation != ledger$generation || !same_ledger(state$ledger, ledger) ||
          !identical(state$directives, directives_sha256(ledger))) {
      maintenance_abort("ledger_inconsistent")
    }
    list(
      directives = directives, directives_state = state,
      rows = as.list(table_row_counts(con)[c(
        "raw_records", "raw_record_revisions", "core_observations", "core_activity_samples"
      )])
    )
  })
  c(list(
    file = file, manifest = manifest, ledger = ledger$generation, ledger_sha256 = ledger$sha256,
    backup_sha256 = about$sha256, manifest_sha256 = sha256_text(text)
  ), result)
}

check_manifest <- function(text, file, about, config, migrations_dir) {
  manifest <- tryCatch(jsonlite::parse_json(text), error = function(e) NULL)
  if (!is.list(manifest) || !identical(manifest$format, BACKUP_FORMAT) ||
        !identical(manifest$backup_id, about$backup_id) ||
        !identical(as.numeric(manifest$database$bytes), file.size(file)) ||
        !identical(manifest$database$sha256, file_sha256(file))) {
    maintenance_abort("backup_damaged")
  }
  if (!identical(manifest$environment, config$environment)) {
    maintenance_abort("environment_differs")
  }
  known <- read_migrations(migrations_dir)
  used <- unlist(manifest$migrations)
  if (length(used) > nrow(known)) maintenance_abort("schema_newer")
  if (!identical(unname(used), known$checksum[seq_along(used)])) maintenance_abort("backup_damaged")
  sound <- with_snapshot(file, function(con) {
    tryCatch(
      {
        check_integrity(con)
        identical(as.list(table_row_counts(con)), lapply(manifest$rows, as.numeric))
      },
      error = function(e) FALSE
    )
  })
  if (!sound) maintenance_abort("backup_damaged")
  manifest
}

# The same generation must have the same content everywhere, and nothing may be newer than what
# the active database knows: that would mean that it was replaced without this procedure.
check_ledger_agrees <- function(ledger, active, manifest) {
  hash_of <- function(generation) {
    if (generation == ledger$generation) {
      ledger$sha256
    } else {
      c(ledger$earlier$sha256[ledger$earlier$generation == generation], NA)[1]
    }
  }
  if (ledger$generation != active$ledger) {
    maintenance_abort(if (active$readable) "ledger_inconsistent" else "ledger_missing")
  }
  if (active$readable && !identical(ledger$sha256, active$sha256)) {
    maintenance_abort("ledger_inconsistent")
  }
  stated <- manifest$ledger$generation
  known <- if (stated > 0) hash_of(stated)
  # An older file can be gone. One that is there must be the one that the backup knew.
  if (stated > 0 && !is.na(known) && !identical(known, manifest$ledger$sha256)) {
    maintenance_abort("ledger_inconsistent")
  }
}

# Encryption with a public key does not say who wrote something. So the content has to be what the
# database and the file beside it know, or what the owner's receipt says.
check_ledger_content <- function(ledger, active, receipt, anchor) {
  content <- directives_sha256(ledger)
  if (active$readable) {
    if (!identical(content, active$directives)) maintenance_abort("ledger_inconsistent")
    return(invisible())
  }
  if (!fits_receipt(ledger, receipt)) maintenance_abort("ledger_inconsistent")
  # Damaged, or lost with the database: then the receipt alone has to do.
  if (is.null(anchor) || isTRUE(anchor$damaged)) {
    return(invisible())
  }
  states <- Filter(Negate(is.null), list(anchor, anchor$announced))
  known <- any(vapply(states, same_directives, TRUE, list(
    generation = ledger$generation, directives = content
  )))
  files <- Filter(Negate(is.null), list(anchor$ledger, anchor$sending))
  if (!known || !any(vapply(files, same_ledger, TRUE, ledger))) {
    maintenance_abort("ledger_inconsistent")
  }
}

# The ledger replaces what the copy knew. Every directive is applied again, whatever the copy says
# about it. Returns their number.
apply_ledger <- function(con, rules, ledger) {
  rows <- function(part) if (is.data.frame(ledger[[part]])) ledger[[part]] else data.frame()
  deletions <- rows("deletions")
  ingest_transaction(con, function() {
    here <- db_query(con, "SELECT deletion_id FROM meta_deletions")$deletion_id
    if (!all(here %in% deletions$deletion_id)) maintenance_abort("ledger_inconsistent")
    if (ledger$generation > 0) save_generations(con, ledger)
    for (row in seq_len(nrow(deletions))) {
      generation <- deletions$generation[row]
      db_execute(
        con, "INSERT INTO meta_deletions (deletion_id, cause, requested_at, generation)
              VALUES (?, ?, ?, ?) ON CONFLICT (deletion_id) DO UPDATE SET
                completed_at = NULL, cleanup = NULL, generation = excluded.generation",
        deletions$deletion_id[row], deletions$cause[row], deletions$requested_at[row], generation
      )
    }
    db_execute(con, "DELETE FROM meta_deletion_suppressions")
    items <- rows("suppressions")
    for (row in seq_len(nrow(items))) {
      db_execute(
        con, "INSERT INTO meta_deletion_suppressions (source_id, domain, identity_key, deletion_id)
              VALUES (?, ?, ?, ?)", ensure_source(con, items$source_key[row]), items$domain[row],
        items$identity_key[row], items$deletion_id[row]
      )
    }
    fields <- rows("redactions")
    for (row in seq_len(nrow(fields))) {
      db_execute(
        con, "INSERT INTO meta_redactions VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING",
        fields$deletion_id[row], fields$operation[row], fields$field_path[row],
        fields$privacy_policy[row]
      )
    }
  })
  for (id in deletions$deletion_id) {
    apply_directive(con, rules, id)
    complete_directive(con, rules, id)
  }
  # A damaged text can hide a removed field, see preview_redaction().
  redacted <- db_query(con, "SELECT DISTINCT operation FROM meta_redactions")$operation
  for (operation in redacted) check_texts(con, operation)
  if (nrow(deletions) > 0) clean_storage(con)
  nrow(deletions)
}

save_generations <- function(con, ledger) {
  save <- function(generation, sha256) {
    db_execute(
      con, "INSERT INTO meta_ledger_generations
              (generation, sha256, recipients, created_at, published_at)
            VALUES (?1, ?2, 'unknown', ?3, ?3) ON CONFLICT (generation) DO UPDATE
              SET sha256 = excluded.sha256, published_at = excluded.published_at,
                  recipients = coalesce(recipients, excluded.recipients)",
      generation, sha256, utc_now()
    )
  }
  for (row in seq_along(ledger$earlier$generation)) {
    save(ledger$earlier$generation[row], ledger$earlier$sha256[row])
  }
  # A directive can belong to a generation whose file is gone.
  gone <- setdiff(
    ledger$deletions$generation, c(ledger$earlier$generation, ledger$generation)
  )
  for (generation in gone) {
    db_execute(
      con, "INSERT INTO meta_ledger_generations (generation, created_at) VALUES (?, ?)
            ON CONFLICT DO NOTHING", generation, utc_now()
    )
  }
  save(ledger$generation, ledger$sha256)
}

# ---- What protects the provider --------------------------------------------------------

# A restoration must not make requests uncounted, pauses shorter or refusals forgotten, and no
# authorization survives it. If the active database cannot be read, nobody knows what was asked
# of the provider, or whether it demanded a pause. Then everything stays stopped until the owner
# says otherwise, because waiting alone proves nothing.
take_over_safety_state <- function(con, config, active) {
  last_day <- as.numeric(Sys.time()) - 86400
  if (active$readable) {
    DBI::dbExecute(con, "ATTACH ? AS active", params = list(config$db_path))
    on.exit(DBI::dbExecute(con, "DETACH active"))
  }
  with_sync <- active$readable && "sync_coordinator" %in%
    DBI::dbGetQuery(con, "SELECT name FROM active.sqlite_schema")$name
  ingest_transaction(con, function() {
    set_metadata(con, "instance", random_id())
    set_metadata(con, "restored_at", utc_now())
    db_execute(con, "DELETE FROM app_metadata WHERE key = 'last_full_check'")
    db_execute(
      con, "UPDATE meta_stage_authorizations SET ended_at = ?, end_reason = 'restored'
            WHERE ended_at IS NULL", utc_now()
    )
    db_execute(con, "UPDATE sync_coordinator SET held = 0, fence = fence + 1")
    if (with_sync) {
      copy_safety_state(con, last_day)
    } else if (!active$readable) {
      db_execute(con, "UPDATE sync_coordinator SET halted_reason = 'recovery_unverified'")
    }
  })
}

copy_safety_state <- function(con, last_day) {
  db_execute(con, "
    UPDATE sync_coordinator AS here SET
      fence = max(here.fence, there.fence) + 1,
      clock_wall = there.clock_wall, clock_uptime = there.clock_uptime,
      clock_boot = there.clock_boot,
      cooldown_set_at = there.cooldown_set_at, cooldown_until = there.cooldown_until,
      cooldown_reason = there.cooldown_reason,
      halted_reason = coalesce(there.halted_reason, here.halted_reason)
    FROM active.sync_coordinator AS there
    WHERE coalesce(there.cooldown_until, 0) >= coalesce(here.cooldown_until, 0)")
  db_execute(con, "
    UPDATE sync_coordinator AS here SET
      fence = max(here.fence, there.fence) + 1,
      halted_reason = coalesce(there.halted_reason, here.halted_reason)
    FROM active.sync_coordinator AS there")
  # The copy has a part of the same requests. The active database has all of them.
  db_execute(con, "DELETE FROM sync_requests WHERE counted_at > ?", last_day)
  recent <- db_query(
    con, "SELECT category, operation, workload, dispatched_at, counted_at, outcome, http_status,
            seconds, bytes FROM active.sync_requests WHERE counted_at > ? ORDER BY request_id",
    last_day
  )
  if (nrow(recent) == 0) {
    return(invisible())
  }
  # One run that stands for all of them.
  run_id <- db_query(con, "
    INSERT INTO sync_runs (fence, mode, state, stop_reason, started_at, finished_at)
    SELECT max(fence, (SELECT coalesce(max(fence), 0) + 1 FROM sync_runs)), 'local',
           'interrupted', 'restored', ?1, ?1 FROM sync_coordinator
    RETURNING run_id", utc_now())$run_id
  db_execute(con, "UPDATE sync_coordinator SET fence = (SELECT max(fence) + 1 FROM sync_runs)")
  for (row in seq_len(nrow(recent))) {
    do.call(db_execute, c(list(
      con, "INSERT INTO sync_requests (run_id, category, operation, workload, dispatched_at,
              counted_at, outcome, http_status, seconds, bytes)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", run_id
    ), unname(as.list(recent[row, ]))))
  }
}

# ---- Exchange --------------------------------------------------------------------------

read_restore_plan <- function(path) {
  file <- file.path(restore_folder(path), RESTORE_PLAN)
  plan <- if (is_plain_file(file)) tryCatch(jsonlite::fromJSON(file), error = function(e) NULL)
  if (is.null(plan)) maintenance_abort("restore_unprepared")
  plan
}

activate_restore <- function(config, backup, source_root, confirmation) {
  path <- config$db_path
  with_restore_lock(path, function() {
    if (identical(read_suspension(path)$reason, "restoring")) maintenance_abort("suspended")
    plan <- read_restore_plan(path)
    require_confirmation(plan, confirmation)
    staged <- file.path(restore_folder(path), ARCHIVE_DATABASE)
    active <- active_state(config)
    if (!identical(active$fingerprint, plan$fingerprint) ||
          !is_plain_file(staged) || !identical(file_sha256(staged), plan$staged_sha256)) {
      maintenance_abort("restore_unprepared")
    }
    # Still the newest ledger on the backup disk.
    dir <- with_active(config, active, function(con) {
      dir <- open_destination(con, config, backup, source_root)
      place <- restored_place(con, config, backup, dir)
      noted <- c("id", "volume", "recipients")
      if (!identical(place[noted], plan$place[noted])) maintenance_abort("restore_unprepared")
      # One from an earlier version does not say them yet.
      if (!identical(read_destination(dir)[noted], place[noted])) {
        write_private_json(place, file.path(dir, DESTINATION_FILE))
      }
      dir
    })
    newest <- plan$directives_state$ledger
    if (max(0, ledger_files(dir)) != newest$generation || newest$generation > 0 &&
          !ledger_file_intact(dir, newest$generation, newest$sha256)) {
      maintenance_abort("ledger_inconsistent")
    }
    # The journal replaces an earlier suspension in one step. What it was about is being replaced.
    suspend_database(
      path, "access", "restoring", staged_sha256 = plan$staged_sha256,
      stamp = exchange_stamp(), fingerprint = plan$fingerprint,
      directives_state = plan$directives_state, earlier = read_suspension(path)
    )
    exchange_databases(config)
  })
}

# Also the way to go on after an interruption. Every step looks at what is there.
continue_restore <- function(config) {
  with_restore_lock(config$db_path, function() {
    if (!identical(read_suspension(config$db_path)$reason, "restoring")) {
      maintenance_abort("restore_unprepared")
    }
    exchange_databases(config)
  })
}

exchange_databases <- function(config) {
  path <- config$db_path
  journal <- read_suspension(path)
  staged <- file.path(restore_folder(path), ARCHIVE_DATABASE)
  # While the new file is in its folder, whatever has the name of the database is the old one.
  kept <- paste0(path, ".replaced-", journal$stamp)
  if (!is.null(journal$undo)) finish_undo(path, kept, journal)
  if (is_plain_file(staged)) {
    move_database(path, kept)
    problem <- while_unchanged(config, kept, journal$fingerprint, function() {
      if (!file.rename(staged, path)) maintenance_abort("tool_failed")
      sync_to_disk(c(path, dirname(path)))
    })
    if (!is.null(problem)) undo_exchange(path, kept, journal, problem)
  }
  # Looked at under its final name, so that it cannot be another one than the owner has confirmed.
  if (!file.exists(path) || !identical(file_sha256(path), journal$staged_sha256)) {
    undo_exchange(path, kept, journal, "restore_unprepared")
  }
  with_database(path, suspended_too = TRUE, function(con) {
    check_integrity(con)
    assert_environment(con, config$environment)
    state <- directives_state(con)
    if (!same_directives(state, journal$directives_state) ||
          !same_ledger(state$ledger, journal$directives_state$ledger)) {
      maintenance_abort("ledger_inconsistent")
    }
    write_anchor(path, state)
  })
  unlink(restore_folder(path), recursive = TRUE)
  lift_suspension(path, "restoring")
  list(restored = TRUE)
}

# The replaced database takes its place again, with whatever was wrong with it before. What has to
# be done is written down first, because an interrupted undo looks like an interrupted exchange.
# Nothing is deleted: an unexpected new file gets the name of a replaced one.
undo_exchange <- function(path, kept, journal, problem) {
  moved <- file.exists(kept)
  # Otherwise the file with the name of the database is still the old one.
  unexpected <- file.exists(path) && (moved || identical(journal$fingerprint, "missing"))
  journal$undo <- list(
    problem = problem, moved = moved,
    aside = if (unexpected) paste0(basename(path), ".replaced-", exchange_stamp())
  )
  write_private_json(journal, suspension_file(path))
  finish_undo(path, kept, journal)
}

# Can be repeated after an interruption at any point. Always stops with the reason of the undo.
finish_undo <- function(path, kept, journal) {
  undo <- journal$undo
  if (!is.null(undo$aside) && (!undo$moved || file.exists(kept))) {
    move_main_last(path, file.path(dirname(path), undo$aside))
  }
  if (undo$moved) move_main_last(kept, path)
  sync_to_disk(dirname(path))
  if (is.null(journal$earlier)) {
    lift_suspension(path, "restoring")
  } else {
    write_private_json(journal$earlier, suspension_file(path))
  }
  maintenance_abort(undo$problem)
}

# As long as the main file is at its old name, something is left to move. Once it is gone, a file
# beside that name belongs to another database.
move_main_last <- function(from, to) {
  if (!file.exists(from)) {
    return(invisible())
  }
  for (suffix in c("-shm", "-wal", "")) {
    old <- paste0(from, suffix)
    new <- paste0(to, suffix)
    if (file.exists(old) && (file.exists(new) || !file.rename(old, new))) {
      maintenance_abort("tool_failed")
    }
  }
  sync_to_disk(dirname(from))
}

# Different also for two restorations in one second.
exchange_stamp <- function() {
  paste0(format(Sys.time(), "%Y%m%dT%H%M%SZ", tz = "UTC"), "-", substr(random_id(), 1, 8))
}

move_database <- function(from, to) {
  # Never over something that is there already.
  if (file.exists(from) && file.exists(to)) maintenance_abort("tool_failed")
  for (suffix in c("", "-wal", "-shm")) {
    old <- paste0(from, suffix)
    if (file.exists(old) && !file.rename(old, paste0(to, suffix))) {
      maintenance_abort("tool_failed")
    }
  }
  sync_to_disk(dirname(from))
}

# Run `fn` if the replaced database is still what the owner has seen. Nobody else can have it open
# from before the comparison until `fn` has ended, so nothing can be written that would be lost.
# Returns NULL, or the code of an error if `fn` did not run.
while_unchanged <- function(config, path, fingerprint, fn) {
  # A missing or damaged database has nothing that could be read. See active_state().
  if (!file.exists(path) || startsWith(fingerprint, "unreadable")) {
    same <- tryCatch(
      identical(active_state(config, path)$fingerprint, fingerprint), error = function(e) FALSE
    )
  } else {
    # The usual settings of the driver would read the file already.
    con <- DBI::dbConnect(RSQLite::SQLite(), path, loadable.extensions = FALSE,
                          synchronous = NULL, cache_size = NULL)
    on.exit(DBI::dbDisconnect(con))
    # Has to come first: then the first reading takes the file for itself and keeps it.
    DBI::dbGetQuery(con, "PRAGMA locking_mode = EXCLUSIVE")
    alone <- tryCatch(
      {
        DBI::dbGetQuery(con, "SELECT count(*) FROM sqlite_master")
        TRUE
      },
      error = function(e) if (says_damaged(e)) NA else FALSE
    )
    if (isFALSE(alone)) {
      return("busy")
    }
    same <- !is.na(alone) && tryCatch(
      identical(restore_fingerprint(con), fingerprint) &&
        is.null(anchor_problem(con, config$db_path)),
      error = function(e) FALSE
    )
  }
  if (!same) {
    return("restore_unprepared")
  }
  fn()
  NULL
}

# ---- Test -----------------------------------------------------------------------------

# A complete restoration into a private folder that is removed afterwards. It shows that this
# identity opens this backup and the ledger, and how long it takes. What exactly was opened is
# noted, because a live stage depends on it.
test_restore <- function(con, config, backup, source_root, rules, migrations_dir, identity, name) {
  began <- proc.time()[["elapsed"]]
  recipient <- identity_recipient(identity, source_root)
  dir <- open_destination(con, config, backup, source_root)
  problem <- ledger_problem(con, dir)
  if (!is.null(problem)) maintenance_abort(problem)
  head <- ledger_head(con)
  staged <- with_private_folder(config$db_path, function(folder) {
    stage_backup(
      folder, dir, config, rules, migrations_dir, identity, name,
      list(readable = TRUE, ledger = head$generation, sha256 = head$sha256,
           directives = directives_state(con)$directives)
    )
  })
  seconds <- proc.time()[["elapsed"]] - began
  ingest_transaction(con, function() {
    db_execute(
      con, "INSERT INTO meta_restore_tests (backup_id, recipient, tested_at, seconds, backup_sha256,
                                            manifest_sha256, ledger_sha256)
            VALUES (?, ?, ?, ?, ?, ?, ?)", staged$manifest$backup_id,
      if (is.na(recipient)) "unknown" else recipient_id(recipient), utc_now(), seconds,
      staged$backup_sha256, staged$manifest_sha256, staged$ledger_sha256
    )
  })
  list(
    backup = name, seconds = seconds, directives = staged$directives, rows = staged$rows,
    identity = if (is.na(recipient)) "unknown" else recipient_id(recipient)
  )
}
