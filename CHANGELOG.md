# Changelog

## Unreleased

### M2.6 Readiness for real data, in progress

Synthetic data only. **The code permits no live stage.**

- Migration 0006: protected history, deletions, redactions, backups, checks, time zone tables and stage authorizations.
- `backend/superset_admin.R`: encrypted backups on a separate disk, restoration, permanent deletion, removal of a field, checks, and the stages of the
  first live use. Whatever cannot be undone needs a preview and its code.
- New system tool: `age`. On Linux also `bwrap`.
- The API answers only to its own hosts and origins.
- The file decoder is isolated by the operating system, and real files are refused without that.
- Lower limits for requests, six hours between routine executions, and kinds of data that the owner can leave out.
- Settings shows what is excluded, refused or not available.
- [Measured](docs/milestones/m2.6-benchmark-report.md) with ten years of invented data and 20 million samples.
- `garmin_check.R --live` and `garmin_fit_check.R --live` are switched off, because they are outside of the stages.

### Security hardening after M2.6

Seven findings of a review, each [reproduced and closed](docs/milestones/m2.6-security-hardening-report.md). Synthetic data only, still no live stage.

- The stage G1 exchanges the key once and touches nothing else. It refuses `--retry`.
- A file beside the database and the ledger on the backup disk have to agree with the list of deletions before anything is read or saved.
- New: `verify-ledger`, `rotate-keys`, and a receipt of the newest ledger, which a restoration without a database needs instead of a number.
- The authorization of a stage holds one backup that both identities have opened. It is compared again at each execution.
- Keys, folders and the volume for backups cannot be exchanged without notice. The file with the public keys must be private.
- A restoration stops if anything that protects the owner has changed since the preview.
- The API needs a session for everything except its health: `make open`. The log no longer has paths or types that a caller sent.
- The encryption of both volumes is checked separately.
- Migration 0007.

### Audit reconciliation

The 17 findings of an outside audit were [checked](docs/milestones/duet-audit-reconciliation.md). Still synthetic data only, no new migration.

- Fixed: a stored record that no longer matches its hash was interpreted without notice. It is now refused, and saved again when it is next read.
- Fixed: after a clock was ahead, changes read by synchronization later stayed out of use until the clock caught up.
- Fixed: an outdated activity was not counted if only its detail was stored.
- Fixed: "Check again" on Overview lost the keyboard focus.
- Corrected texts that were out of date, in the documents, the API description and Settings.
- The backend tests copy an empty database instead of migrating one each time, and CI runs them in two processes.
- `@types/node` now matches the Node.js version in use.

### M2.5 Synchronization

Tested with synthetic data only. **Reading from Garmin is refused in the code until M2.6**, and nothing runs by itself.

- Migration 0005: a queue, request counts, coverage by day, executions, noted absences and results of file checks.
- One execution reads recent days, history and old data in fixed shares, one request at a time, within limits for each execution,
  hour and day. It continues where the last one stopped, also after a crash.
- A file is used only if it does not contradict its activity in start, elapsed time and sport.
- A record that disappears at Garmin is noted and never deleted.
- `backend/garmin_sync.R` shows the state, interprets stored data again and stops a run.
- `GET /api/v1/sync/status`, and a panel in Settings.
- Requests to Garmin ignore proxy settings of the environment.
- Settings for all limits in an optional file. No setting can raise a limit.

### M2.4c Samples and laps

Storage is tested with synthetic files only. No real recording is stored, and no command imports one yet.

- Migration 0004: four tables for compressed blocks, recordings, samples and laps.
- The [44 FIT fields](docs/database/fit-recordings.md) approved by the owner can be stored, as the exact numbers of the file. Everything
  else is dropped in the decoder's process.
- A recording is replaced as a whole. Earlier revisions stay, and their samples can be calculated again.
- Which lap a sample is in is calculated. Exact, inferred and ambiguous cases are kept apart, also in the owner's check.
- The owner's check now takes one activity, one download and one token request. The owner ran it once: samples are placed in their laps and
  session correctly in that recording.
- `fit-file-parser` 7.2.0 is accepted ([decision 9](docs/decisions/0009-fit-decoder.md)). `digest`, already installed, is now a direct dependency for a checksum.

### M2.4b Check of real files

The owner checked three past activities. The files were deleted and nothing is stored.

- Fixed: samples were reported outside their laps and sessions, because the time of a summary message was taken as its
  end. The end is now start plus elapsed time, Garmin's own rule.
- The check reports whether summaries come first in a file and what their message times agree with.
- Proposed [which FIT fields may be stored](docs/database/fit-recordings.md).

### M2.4a Original activity files: check for the owner

Tested with synthetic files only.

- `backend/garmin_fit_check.R` inspects at most three original files, prints counts and field names, and deletes them.
- Downloads go to a private file, with limits on size and time, and are never repeated.
- Archives are checked before unpacking. FIT files are decoded in a restricted process with limits on memory and time.
- New dependency: `fit-file-parser` 7.2.0, provisional ([decision 9](docs/decisions/0009-fit-decoder.md)).
- The backend now needs Node.js for this check, and `make setup` installs the decoder.

### M2.3 Canonical normalization

Tested with synthetic records only.

- Migration 0003: ten tables for observations, their versions, lineage, missing-value statuses and measurements.
- Measurement dictionary, version 1, with a generated [list of measurements](docs/database/measurements.md).
- The list and the detail of an activity become one observation. Where they disagree, the value is empty and marked
  (owner decision OD-06).
- Every change keeps the earlier interpretation and the source revisions behind it.
- HRV, and all measurements without a stated unit, stay in the raw layer.

### M2.2 Raw source persistence

Tested with synthetic records only.

- Migration 0002: ten tables for sources, batches, records, revisions, retrievals, validation and deletion traces.
- Only the 195 fields approved by the owner can be stored. Everything else is dropped before it is hashed or saved.
- A verified copy is made before an existing database is upgraded, and connection settings are read back.
- `openssl` is now a direct dependency. It was installed already.

### M2.1 Database architecture and schema design

Documentation only. No table, migration, code, test or dependency changed.

- Recorded the owner's final acceptance of M1.3.
- [Decision 8](docs/decisions/0008-database-architecture.md) lists the 27 approved database decisions.
- Proposed design in the [data model](docs/data-model.md) and `docs/database/`: tables, identity and revisions,
  measurement dictionary, privacy and deletion, operations and recovery, acceptance plan, open decisions.
- Backup targets replaced by the approved ones: 90 days, and provisionally 30 minutes to restore.

### M1.3b Live Garmin acceptance closeout

Documentation only. No application code, test, dependency or contract changed.

- Recorded the owner's two live checks: all six operations succeeded, and activities, one activity
  detail and daily summaries had real records. Sleep, HRV and weight were empty.
- New [Garmin capabilities](docs/integrations/garmin-capabilities.md): evidence levels, observed
  fields, documented units, open questions and privacy findings.
- New [roadmap](docs/roadmap.md) with the six parts of M2, accepted deferrals and the backlog.
- Rules for M2 and the design approval gate. Decision 7 accepted.

### M1.3a Historical Garmin verification tooling

Tested with synthetic responses only. M1.3 itself is not complete.

- `garmin_check.R` accepts `--from` and `--to`, for at most 7 past days, and `--help`.
- Its report always lists all six operations, and separates skipped, empty, valid, invalid,
  incomplete and failed ones. Exit status 2 now also covers an incomplete list.
- Field names that Garmin does not document are no longer printed.
- Fixed: a "no data" answer (204) was reported as 200.
- Fixed: an owner identifier inside sleep records was not removed.
- Tests no longer inherit superset settings from the shell.

### M1.2 Official Garmin integration foundation

Tested with synthetic responses only. No real account has been contacted.

- Read-only adapter for six documented operations: activity list and detail, sleep, HRV, daily
  summary and weight.
- API key read from a protected file, and access token kept in memory.
- Fixed destination, limits on time, size, retries and paging, and errors without private details.
- Location and identity fields removed from every record.
- `GET /api/v1/integrations/garmin/status` and a Garmin section in Settings.
- `backend/garmin_check.R`, a live check for the owner to run in M1.3.
- Node.js 24 is now required for development.

### M1.1 Repository and engineering foundation

- R API with `GET /api/v1/health`, validated configuration and JSON logs.
- SQLite connection layer, and forward-only migrations that roll back on failure.
- React dashboard shell with nine pages, three theme options and live backend status.
- Example ECharts chart using labeled synthetic data.
- Backend, component and browser tests, and a GitHub Actions workflow.
- Architecture, requirements, data model and process documentation.
