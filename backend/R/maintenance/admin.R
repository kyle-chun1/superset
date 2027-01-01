# The command line for everything that protects or removes stored data. Whatever cannot be undone
# takes two steps: a preview that changes nothing and prints a confirmation, and the same command
# with that confirmation. There is no option that skips the first step.
#
# Output holds counts, times, names of backups and fixed codes. It holds no measurement, no path and
# no identifier, except for what the owner has to compare in a preview.

ADMIN_HELP <- "Look after the local database of superset.

Usage, from the backend directory: Rscript superset_admin.R COMMAND [OPTIONS]

  status                        What is overdue, suspended, waiting or left behind.

Backups, encrypted for two public keys, on a separate disk:
  set-up-backups [--separate-disk-confirmed]
  backup [--before-stage]       Make and verify one.
  list-backups
  test-restore --backup NAME --identity FILE
                                Restore into a private folder, check it and remove it again.
  remove-expired [--confirm CODE]
                                Backups older than 90 days that nothing needs.
  purge-deleted [--confirm CODE]
                                Older backups that can still hold what was deleted or redacted.
  remove-leftovers [--confirm CODE]
                                Unencrypted copies of earlier upgrades and restorations.
  rotate-keys --identity FILE --second-identity FILE [--confirm CODE]
                                Approve the two public keys that are in the settings now.
  verify-ledger --identity FILE Compare the list of deletions with the newest ledger, if the file
                                that protects it is lost.

Restoration:
  prepare-restore --backup NAME --identity FILE [--ledger RECEIPT]
  activate-restore --confirm CODE
  continue-restore              After an interruption.
  release-recovery --no-provider-pause-confirmed

Privacy:
  delete --list FILE [--confirm CODE]
                                FILE has one line for each observation, such as: activity id:123
  redact [--confirm CODE]       Remove what the present storage policy does not allow any more.
  resume                        Finish a deletion or redaction that was interrupted.

Checks:
  check-quick                   The structure of the file.
  check [--minutes NUMBER]      Everything. It goes on where it stopped if nothing has changed.

Stages of the first live use. Nothing here contacts Garmin:
  authorize-stage --request FILE [--confirm CODE]
  end-stage                     Take back the present authorization.
  stage-report --stage NAME
  accept-stage --stage NAME

A command that removes or replaces something first prints a preview with a code. Read it, and run
the command again with --confirm and that code.

Exit status: 0 done, 1 refused or failed, 2 a check was not finished in its time."

# Options of each command. "!" marks one that is needed, and "=" one that has a value.
ADMIN_COMMANDS <- list(
  help = character(), status = character(),
  `set-up-backups` = "separate-disk-confirmed", backup = "before-stage",
  `list-backups` = character(), `test-restore` = c("backup=!", "identity=!"),
  `remove-expired` = "confirm=", `purge-deleted` = "confirm=", `remove-leftovers` = "confirm=",
  `prepare-restore` = c("backup=!", "identity=!", "ledger="),
  `rotate-keys` = c("identity=!", "second-identity=!", "confirm="),
  `verify-ledger` = c("identity=!", "confirm="),
  `activate-restore` = "confirm=!", `continue-restore` = character(),
  `release-recovery` = "no-provider-pause-confirmed!",
  delete = c("list=!", "confirm="), redact = "confirm=", resume = character(),
  `check-quick` = character(), check = "minutes=",
  `authorize-stage` = c("request=!", "confirm="), `end-stage` = character(),
  `stage-report` = "stage=!", `accept-stage` = "stage=!"
)

# Returns list(command, options). A message never repeats an argument.
parse_admin_arguments <- function(args) {
  refuse <- function(problem) config_error(problem, " Run it with help for usage.")
  if (length(args) == 0 || !args[1] %in% names(ADMIN_COMMANDS)) {
    refuse("This command does not exist.")
  }
  known <- ADMIN_COMMANDS[[args[1]]]
  names <- sub("[=!]+$", "", known)
  options <- list()
  rest <- args[-1]
  while (length(rest) > 0) {
    place <- match(rest[1], paste0("--", names))
    if (is.na(place) || names[place] %in% names(options)) {
      refuse("An option does not exist here, or was given more than once.")
    }
    if (grepl("=", known[place])) {
      if (length(rest) < 2 || !nzchar(rest[2]) || startsWith(rest[2], "--")) {
        refuse("An option has no value.")
      }
      options[[names[place]]] <- rest[2]
      rest <- rest[-(1:2)]
    } else {
      options[[names[place]]] <- TRUE
      rest <- rest[-1]
    }
  }
  if (!all(names[grepl("!", known)] %in% names(options))) refuse("An option is missing.")
  for (name in intersect(names(options), "minutes")) {
    if (!grepl("^[0-9]{1,8}$", options[[name]])) refuse("A number is not valid.")
    options[[name]] <- as.integer(options[[name]])
  }
  list(command = args[1], options = options)
}

# `load()` returns list(config, backup, garmin, sync, source_root). Returns the exit status and the
# text to print. `permitted` is for tests.
run_admin_command <- function(args, load, migrations_dir = "migrations",
                              definitions_dir = "definitions", permitted = LIVE_STAGES_PERMITTED,
                              ...) {
  failed <- function(text) list(status = 1L, output = NULL, error = text)
  tryCatch(
    {
      parsed <- parse_admin_arguments(args)
      if (parsed$command == "help") {
        return(list(status = 0L, output = ADMIN_HELP, error = NULL))
      }
      use <- load()
      if (!is.null(use$backup$problem)) config_error(use$backup$problem)
      use$rules <- load_rules(definitions_dir)
      use$migrations_dir <- migrations_dir
      use$permitted <- permitted
      use$more <- list(...)
      result <- admin_action(parsed$command, parsed$options, use)
      list(
        status = if (identical(result$state, "interrupted")) 2L else
          if (identical(result$state, "failed") || sum(unlist(result$findings)) > 0) 1L else 0L,
        output = as.character(jsonlite::toJSON(
          result, auto_unbox = TRUE, pretty = TRUE, null = "null", na = "null", digits = 3
        )), error = NULL
      )
    },
    interrupt = function(e) {
      failed("The command was interrupted. Run status to see whether something is unfinished.")
    },
    error = function(e) {
      failed(if (inherits(e, SAFE_ERRORS)) conditionMessage(e) else MAINTENANCE_ERRORS$unexpected)
    }
  )
}

ADMIN_REPAIRS <- list(
  redact = "privacy_violated",
  resume = c("privacy_violated", "ledger_inconsistent", "references_broken"),
  backup = "ledger_inconsistent", `verify-ledger` = "ledger_inconsistent"
)

admin_action <- function(command, options, use) {
  path <- use$config$db_path
  # These work without a usable database.
  if (command == "prepare-restore") {
    plan <- prepare_restore(
      use$config, use$backup, use$source_root, use$rules, use$migrations_dir, options$identity,
      options$backup, options$ledger
    )
    return(plan[setdiff(
      names(plan), c("staged_sha256", "fingerprint", "recipient", "directives_state", "place")
    )])
  }
  if (command == "activate-restore") {
    return(activate_restore(use$config, use$backup, use$source_root, options$confirm))
  }
  if (command == "continue-restore") {
    return(continue_restore(use$config))
  }
  if (!file.exists(path)) maintenance_abort("not_ready")
  if (command == "status") {
    return(admin_status(use))
  }
  checks <- command %in% c("check", "check-quick")
  # A check must run on what is suspended, and a redaction is what ends unapproved fields.
  allowed <- if (checks) {
    c("structure_damaged", "references_broken", "privacy_violated", "ledger_inconsistent",
      "limit_exceeded")
  } else {
    # And only these repair what they name. A backup writes a lost ledger again.
    ADMIN_REPAIRS[[command]]
  }
  with_maintenance(path, suspended = allowed, function(con) {
    # A damaged file may not even say which migrations it has.
    if (command %in% c("set-up-backups", "verify-ledger")) {
      # Needed before an older database can be upgraded.
      if (!DBI::dbExistsTable(con, "app_metadata")) maintenance_abort("not_ready")
      assert_environment(con, use$config$environment)
    } else if (!checks) {
      require_current_schema(con, use)
    }
    ADMIN_ACTIONS[[command]](con, options, use)
  })
}

require_current_schema <- function(con, use) {
  ready <- DBI::dbExistsTable(con, "schema_migrations") &&
    nrow(pending_migrations(con, read_migrations(use$migrations_dir))) == 0
  if (!ready) maintenance_abort("not_ready")
  assert_environment(con, use$config$environment)
}

# Without a confirmation the preview is the result.
in_two_steps <- function(options, preview, act) {
  if (is.null(options$confirm)) preview() else c(list(done = TRUE), act(options$confirm))
}

ADMIN_ACTIONS <- list(
  `set-up-backups` = function(con, options, use) {
    set_up_destination(
      con, use$config, use$backup, use$source_root, isTRUE(options[["separate-disk-confirmed"]])
    )
    # Public, and for the owner to compare with the two identities.
    list(done = TRUE, approved_keys = use$backup$recipients)
  },
  backup = function(con, options, use) {
    kind <- if (isTRUE(options[["before-stage"]])) "live_stage" else "routine"
    about <- create_backup(con, use$config, use$backup, use$source_root, kind)
    list(done = TRUE, name = about$name, bytes = about$bytes, seconds = about$seconds,
         verified = TRUE, restored = FALSE, ledger_receipt = ledger_receipt(ledger_head(con)))
  },
  `rotate-keys` = function(con, options, use) {
    rotate <- function(code) {
      rotate_recipients(
        con, use$config, use$backup, use$source_root, use$rules, use$migrations_dir,
        c(options$identity, options[["second-identity"]]), code
      )
    }
    in_two_steps(options, function() rotate(NULL), rotate)
  },
  `verify-ledger` = function(con, options, use) {
    dir <- open_destination(con, use$config, use$backup, use$source_root)
    verify_ledger(con, dir, options$identity, use$source_root, options$confirm)
  },
  `list-backups` = function(con, options, use) {
    found <- list_backups(open_destination(con, use$config, use$backup, use$source_root))
    held <- db_query(con, "SELECT backup_id FROM meta_backups WHERE held_for IS NOT NULL")$backup_id
    tested <- db_query(con, "SELECT DISTINCT backup_id FROM meta_restore_tests")$backup_id
    found$restore_tested <- found$backup_id %in% tested
    found$held <- found$backup_id %in% held
    list(backups = found[c("name", "kind", "created_at", "bytes", "ledger_generation", "sound",
                           "restore_tested", "held")])
  },
  `test-restore` = function(con, options, use) {
    test_restore(con, use$config, use$backup, use$source_root, use$rules, use$migrations_dir,
                 options$identity, options$backup)
  },
  `remove-expired` = function(con, options, use) removal(con, options, use, "expired"),
  `purge-deleted` = function(con, options, use) removal(con, options, use, "affected"),
  `remove-leftovers` = function(con, options, use) removal(con, options, use, "leftover"),
  `release-recovery` = function(con, options, use) {
    release_recovery(con)
    list(done = TRUE)
  },
  delete = function(con, options, use) {
    items <- read_deletion_list(options$list, use$source_root)
    in_two_steps(options, function() {
      with_implications(con, use, preview_deletion(con, items))
    }, function(code) {
      with_receipt(con, delete_items(
        con, use$config, use$backup, use$source_root, use$rules, items, code
      ))
    })
  },
  redact = function(con, options, use) {
    in_two_steps(options, function() {
      with_implications(con, use, preview_redaction(con, use$rules))
    }, function(code) {
      with_receipt(con, redact_history(
        con, use$config, use$backup, use$source_root, use$rules, code
      ))
    })
  },
  resume = function(con, options, use) {
    with_receipt(con, c(list(done = TRUE), resume_privacy(
      con, use$config, use$backup, use$source_root, use$rules
    )))
  },
  `check-quick` = function(con, options, use) {
    list(state = if (check_structure(con, "quick")) "complete" else "failed")
  },
  check = function(con, options, use) {
    minutes <- if (is.null(options$minutes)) 15L else options$minutes
    # Without the disk, the checks of the database itself still say something.
    dir <- tryCatch(
      open_destination(con, use$config, use$backup, use$source_root),
      maintenance_error = function(e) NULL
    )
    result <- check_everything(con, use$rules, dir, minutes * 60)
    c(result, list(backup_disk_checked = !is.null(dir)))
  },
  `authorize-stage` = function(con, options, use) {
    request <- read_stage_request(options$request, use$source_root, format(Sys.Date()))
    if (is.null(request)) maintenance_abort("stage_invalid")
    more <- c(list(permitted = use$permitted), use$more)
    in_two_steps(options, function() {
      preview <- do.call(preview_stage, c(list(con, use, request), more))
      list(
        kind = "stage", request = request, ready = as.list(preview$ready),
        can_be_authorized = all(preview$ready), code = substr(preview$code, 1, 12),
        confirmation = preview$confirmation
      )
    }, function(code) {
      do.call(authorize_stage, c(list(con, use, request, code), more))
      list(stage = request$stage)
    })
  },
  `end-stage` = function(con, options, use) {
    list(done = TRUE, ended = ingest_transaction(con, function() {
      end_authorizations(con, "withdrawn")
    }))
  },
  `stage-report` = function(con, options, use) stage_report(con, options$stage),
  `accept-stage` = function(con, options, use) {
    accept_stage(con, options$stage)
    list(done = TRUE)
  }
)

with_receipt <- function(con, result) {
  c(result, list(ledger_receipt = ledger_receipt(ledger_head(con))))
}

removal <- function(con, options, use, which) {
  in_two_steps(options, function() {
    preview <- preview_removal(con, use$config, use$backup, use$source_root, which)
    c(preview[c("kind", "files", "replacement", "counts")], list(irreversible = TRUE),
      preview["confirmation"])
  }, function(code) {
    remove_files(con, use$config, use$backup, use$source_root, which, code)
  })
}

# What a deletion or redaction means for everything outside of the database.
with_implications <- function(con, use, preview) {
  dir <- open_destination(con, use$config, use$backup, use$source_root)
  c(preview[setdiff(names(preview), c("source_id", "confirmation"))], list(
    irreversible = TRUE,
    backups_that_keep_it = nrow(list_backups(dir)),
    until = "They are older than 90 days and removed, or purge-deleted is used.",
    next_ledger = ledger_head(con)$generation + 1,
    unencrypted_copies = length(leftover_copies(use$config$db_path))
  ), preview["confirmation"])
}

# What the log says at every start, as fixed codes. A start never fails because of it.
overdue_work <- function(path) {
  tryCatch(
    {
      suspension <- read_suspension(path)
      found <- if (!is.null(suspension)) "suspended"
      if (identical(suspension$scope, "access")) {
        return(found)
      }
      c(found, with_database(path, function(con) {
        if (!holds_personal_data(con)) {
          return(NULL)
        }
        backups <- backup_status(con)
        checks <- integrity_status(con)
        c(
          if (backups$backup_overdue) "backup", if (backups$restore_test_overdue) "restore_test",
          if (checks$full_overdue || checks$content_overdue) "full_check",
          if (nrow(open_deletions(con)) > 0) "unfinished_deletion",
          if (!is.null(anchor_problem(con))) "deletion_list"
        )
      }))
    },
    error = function(e) "unknown"
  )
}

# Everything that needs the owner, without the lock, so that it also works during an execution.
admin_status <- function(use) {
  path <- use$config$db_path
  suspension <- read_suspension(path)
  outside <- list(
    suspended = if (!is.null(suspension)) suspension[c("scope", "reason", "since")],
    restoration = if (dir.exists(restore_folder(path))) "prepared_or_interrupted" else "none",
    unencrypted_copies = length(leftover_copies(path)),
    # From the file beside the database, so that it is there when the database is not.
    ledger_receipt = tryCatch(ledger_receipt(read_anchor(path)$ledger), error = function(e) NULL),
    backup_settings = if (is.null(use$backup$dir)) {
      "missing"
    } else if (length(use$backup$recipients) != 2) {
      "public_keys_missing"
    } else {
      "present"
    }
  )
  inside <- tryCatch(
    with_database(path, suspended_too = TRUE, function(con) {
      require_current_schema(con, use)
      integrity <- integrity_status(con)
      dir <- tryCatch(
        open_destination(con, use$config, use$backup, use$source_root),
        maintenance_error = function(e) e$code
      )
      there <- is.character(dir) && dir.exists(dir)
      stage <- as.list(db_query(con, "
        SELECT stage, executions, max_executions, expires_at > unixepoch() AS in_time
        FROM meta_stage_authorizations WHERE ended_at IS NULL"))
      list(
        database = "readable",
        backups = c(backup_status(con), list(
          disk = if (there) "ready" else dir,
          expired = if (there) nrow(expired_backups(con, dir)),
          may_hold_deleted_data = if (there) nrow(affected_backups(con, dir))
        )),
        ledger_generation = ledger_head(con)$generation,
        ledger_problem = if (there) ledger_problem(con, dir) else anchor_problem(con),
        unfinished_deletions = nrow(open_deletions(con)),
        storage_cleanup_due = db_query(con, "
          SELECT count(*) AS n FROM meta_deletions
          WHERE completed_at IS NOT NULL AND cleanup IS NOT 'complete'")$n,
        checks = integrity[c("quick_overdue", "full_overdue", "content_overdue")],
        outdated_time_zones = outdated_time_zones(con),
        stage = if (length(stage$stage) == 1) stage
      )
    }),
    error = function(e) list(database = safe_reason(e))
  )
  c(outside, inside)
}
