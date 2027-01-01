# Working on superset

Instructions for every contributor and coding agent. This repository, not any
conversation, is the source of technical context.

## Purpose

superset is one person's fitness analytics application. The owner studies statistics:
numerical correctness, transparent methods and reproducibility come before features.

Priorities, in order: correctness, data integrity, privacy and security, reproducibility,
maintainability, usability, performance, sophistication.

## Roles

- **Kyle, project owner:** sets scope, approves architecture, merges and deploys.
- **Yakul, planning and technical review:** writes specifications and reviews reports.
- **Implementation agent:** implements the authorized milestone, tests it and reports.

## Ask the owner first

- Starting a milestone, or anything outside the current one. M2.6, readiness for real data, is in
  progress. Its synthetic part is authorized. Each live stage G1 to G6, a schedule, and every operation on
  the owner's real database, backups or keys needs a separate authorization. See [docs/roadmap.md](docs/roadmap.md).
- Changing the stack or architecture in [docs/architecture.md](docs/architecture.md).
- Merging a pull request, deploying, or touching the production server.
- Sending data to any outside service.

Decide routine implementation details yourself. Record material ones in `docs/decisions/`.

## Rules

**Data**
- Use synthetic data only, labeled as synthetic wherever a person can see it.
- Never commit or print real fitness data, credentials or databases.
- Missing stays missing. Never turn it into zero or fill it in silently.
- Never replace a measurement with an estimate. Keep both and say which is which.
- Invalid or unresolved values never silently enter statistics. Give no unit without evidence.
- Follow the [rules for M2](docs/data-model.md#rules-for-m2) and the approved
  [database decisions](docs/decisions/0008-database-architecture.md). If one seems impractical,
  ask. Do not change it.
- Store metric units and UTC timestamps. Convert only for display.

**Statistics**
- Canonical metrics and models belong in R, never in the frontend.
- Follow [docs/statistical-methodology.md](docs/statistical-methodology.md). Check results
  against an independent calculation.
- Do not present association as causation or invent composite scores.

**Honesty in the interface**
- Show real state only. An unbuilt or unconnected feature must say so.

**Backend**
- `R/api` handles HTTP, `R/services` holds application logic, `R/database` holds SQL access.
- Read configuration only in `R/config.R`. Open databases only through `with_database()`.
- Use query parameters for values. Never build SQL from input.
- Schema changes are new files in `backend/migrations/`. Never edit an applied one. The
  rules are at the top of `R/database/migrations.R`.
- Never edit a version folder in `backend/definitions/` that has processed data. Add a new one.
  Rules written in R have a version constant that changes with them.

**Garmin**
- Use only behavior found in the official sources listed in
  [docs/integrations/garmin.md](docs/integrations/garmin.md), and record its basis there.
- Never ask for, read or use a real key, and never run `garmin_check.R`,
  `garmin_fit_check.R` or `garmin_sync.R` with `--live`. Only the owner does.
- `LIVE_SYNC_AUTHORIZED` stays `FALSE` and `LIVE_STAGES_PERMITTED` stays empty until the owner permits one stage. Never make an
  authorization for the owner.
- Everything synchronization asks for goes through `R/sync/requests.R`, which counts, waits and repeats.
  Never add a second place, and never raise a limit in `R/sync/settings.R` without the owner.
- Every transaction of synchronization checks ownership. Save through `ingest_transaction()` only.
- Signal failures with `garmin_abort()` and fixed text. Never attach a request, response, path
  or library error.
- Keep the destination fixed. Tests replace `send` and never the logic above it.
- The live check prints only documented field names. Never widen that to arbitrary names.
- The owner's computer has a real key. Run tests only through the test commands, which set
  `SUPERSET_ENV=test` and ignore `.env`.
- Original files follow [the guide](docs/integrations/garmin-files.md): one attempt, private folder,
  separate process, deleted at once. Never raise a limit or keep a file without the owner.
- Store only the FIT fields in [the approved list](docs/database/fit-recordings.md). Another field needs the owner.
- Mocked tests are not live acceptance. Use the evidence levels in
  [garmin-capabilities.md](docs/integrations/garmin-capabilities.md), and never turn the owner's
  reports into fixtures.

**Protecting data**
- History changes only inside `allow_history_change()`. Never drop a trigger, and never recalculate a hash to make damage disappear.
- A new table that refers to an observation or a record belongs in `R/maintenance/deletion.R`. A test finds a missing one.
- Never read or ask for a private identity. Tests make their own.
- `superset_admin.R` is for the owner. Use it only with a test database.
- Everything irreversible shows a preview first. Never add an option that skips it.

**API**
- Only the hosts and origins in `R/api/access.R` get an answer.
- Change `contracts/openapi.yaml` first, then run `npm run api:types` in `frontend/`.

**Dependencies**
- Add one only when it is clearly needed, and note why in the pull request.
- R: list direct packages in `backend/DESCRIPTION`, then run `renv::snapshot()`.
- npm: exact versions, with npm 11 or newer.

## Workflow

1. Branch from `main`. Keep commits cohesive and messages descriptive.
2. Write tests with the change. Every bug fix gets a test that failed before it.
3. Run `make check`.
4. Review staged files for personal data and secrets.
5. Update the documentation and `CHANGELOG.md` to match what now exists.
6. Open a pull request with results and limitations. The owner merges.

Never force-push shared branches or rewrite published history.

## Reporting

Report each acceptance criterion as PASS, FAIL, BLOCKED or NOT RUN, with evidence. PASS
means you ran it. Never state a CI result, URL or measurement you did not observe.
