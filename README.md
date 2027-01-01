# Superset

A private, single-user fitness analytics application. It will bring resistance training,
running, recovery, body measurements, nutrition, scheduling and forecasting into one
dashboard, with statistics that are documented and reproducible.

It is a personal project and is unrelated to Apache Superset.

**Latest milestone: M2.5, synchronization**, [complete](docs/milestones/m2.5-report.md) with synthetic data and merged. The findings of an
[outside audit](docs/milestones/duet-audit-reconciliation.md) were checked after it. **M2.6, readiness for real data, is in progress:** the part without real data is built. No real record is stored, and synchronization refuses to contact Garmin. See the [roadmap](docs/roadmap.md).

## What works today

| Area | Status |
|---|---|
| R API with a health endpoint | Works |
| SQLite database with versioned migrations | Works |
| [Raw and canonical storage](docs/data-model.md) | Built and tested with **synthetic data only** |
| Dashboard shell, nine pages, light/dark/system themes | Works |
| Example chart on Overview | Works, **synthetic data only** |
| Running, Strength, Recovery, Body, Nutrition, Schedule, Analytics | Not built, pages describe the plan |
| Garmin adapter | Built and tested with **synthetic responses only**, off by default |
| Garmin live access | All six reads succeeded in the owner's check. Real activities and daily summaries seen. **Sleep, HRV and weight were empty** |
| Original activity files (FIT) | Bounded check for the owner, used by the owner in two runs on real files. Storage of samples and laps tested with **synthetic files only** |
| [Synchronization](docs/integrations/synchronization.md) | History, recent days and later checks with limits and recovery. Tested with **synthetic data only. Contacting Garmin is refused** |
| Google Calendar | Not connected |
| Encrypted backups, restoration, permanent deletion | Built, tested with synthetic data, not set up |
| Login, HTTPS, deployment | Not built |

## Stack

React, TypeScript, Vite and Apache ECharts in front of an R backend (Plumber, DBI,
RSQLite) and SQLite. `contracts/openapi.yaml` defines the API between them.

## Prerequisites

| Tool | Requirement | Tested locally |
|---|---|---|
| R | 4.4.x | 4.4.1 |
| Node.js, also used by the backend's file decoder | 24 LTS or newer | 24.24.0 |
| [age](https://age-encryption.org) | 1.1, for backups and the backend tests. On Linux also `bubblewrap` | 1.4.0 |
| npm | 11, included with Node.js 24 | 11.21.3 |
| make, bash, git | any recent version | macOS |

`npm ci` prints notices about install scripts and two deprecated packages. They are known and
do not block anything. Do not approve install scripts for them.

## Run it

```bash
make setup
```

```bash
make dev
```

When both parts run, open and sign in to the application from another terminal:

```bash
make open
```

Repeat that after each start. Without it, <http://127.0.0.1:5173> shows that it is not signed in. `make backend` and `make frontend` start each half
separately. The API creates and upgrades the development database when it starts.
`make db-init` does only that step.

Settings are optional. To change ports or the database location, copy `.env.example` to
`.env`. By default the database is in R's per-user data directory, outside this repository.

### Garmin

Garmin is off and needs no setup. `.env.example` lists its settings. Only the
owner contacts Garmin, with a check that covers at most 7 days and saves nothing. To see its
options without contacting anyone, run this from `backend/`:

```bash
Rscript garmin_check.R --help
```

A second check inspects the original file of one activity and deletes it at once. See
[original activity files](docs/integrations/garmin-files.md).

See [docs/integrations/garmin.md](docs/integrations/garmin.md). Settings does not show the result of
that check, because nothing is saved.

Settings and `Rscript garmin_sync.R --status` show the state of [synchronization](docs/integrations/synchronization.md).
There is nothing to synchronize before the owner permits the first live stage of M2.6.

## Test it

```bash
make check
```

That runs everything CI runs except secret scanning. The parts are `make test-backend`,
`make test-decoder`, `make test-frontend`, `make test-e2e`, `make typecheck`, `make lint`, `make contract`,
`make build` and `make audit`. Run `make` to list every command.

## Layout

| Path | Contents |
|---|---|
| `backend/` | R API, database code, migrations and tests |
| `frontend/` | React application, component tests (`tests/`) and browser tests (`e2e/`) |
| `contracts/` | OpenAPI document |
| `scripts/` | Development scripts used by the Makefile |
| `docs/` | Architecture, requirements, data model, decisions and milestones |

Contributors and coding agents should start with [AGENTS.md](AGENTS.md).

## Privacy and security

- Never commit real fitness data, databases, exports, credentials or `.env`. A private
  repository is not a safe place for health data.
- The API accepts only loopback addresses, and a [random key](docs/api.md#signing-in) for each start. That does not keep out programs
  that run as the owner. **It is a development server,
  not a production one.**
- The running application makes no requests to outside services. Only the two separate Garmin checks
  can, and only when the owner starts them.
- Tests cannot reach Garmin and need no credentials.

## Known limitations

- Garmin sleep, HRV and weight have not been seen with real records. Several units, update behavior,
  and long history are unverified. Original files were seen from one kind of device only. See
  [Garmin capabilities](docs/integrations/garmin-capabilities.md).
- CI does not check R packages for known vulnerabilities, because the available tool needs
  a third-party account.
- Browser tests cover Chromium only.

## Acknowledgment

Superset is developed and maintained by Kyle Chun using an AI-assisted engineering workflow involving
ChatGPT, Claude Code, and OpenAI Codex. Architectural decisions and milestone acceptance remain under
the owner's control.
