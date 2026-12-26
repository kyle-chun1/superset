# Changelog

## Unreleased

### M1.3a Historical Garmin verification tooling

Tested with synthetic responses only. M1.3 itself is not complete.

- `garmin_check.R` accepts `--from` and `--to`, for at most 7 past days, and `--help`.
- Its report always lists all six operations, and separates skipped, empty, valid, invalid,
  incomplete and failed ones. Exit status 2 now also covers an incomplete list.
- Field names that Garmin does not document are no longer printed.
- Fixed: a "no data" answer (204) was reported as 200.
- Fixed: an owner identifier inside sleep records was not removed.
- Tests no longer inherit Superset settings from the shell.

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
