# Superset

A private, single-user fitness analytics application. It will bring resistance training,
running, recovery, body measurements, nutrition, scheduling and forecasting into one
dashboard, with statistics that are documented and reproducible.

It is a personal project and is unrelated to Apache Superset.

**Current milestone: M1.1, repository and engineering foundation (in review).**

## What works today

| Area | Status |
|---|---|
| R API with a health endpoint | Works |
| SQLite database with versioned migrations | Works, holds no domain tables |
| Dashboard shell, nine pages, light/dark/system themes | Works |
| Example chart on Overview | Works, **synthetic data only** |
| Running, Strength, Recovery, Body, Nutrition, Schedule, Analytics | Not built, pages describe the plan |
| Garmin and Google Calendar | Not connected |
| Login, HTTPS, deployment, backups | Not built |

## Stack

React, TypeScript, Vite and Apache ECharts in front of an R backend (Plumber, DBI,
RSQLite) and SQLite. `contracts/openapi.yaml` defines the API between them.

## Prerequisites

| Tool | Requirement | Tested locally |
|---|---|---|
| R | 4.4.x | 4.4.1 |
| Node.js | 22.12 or newer, **24 LTS recommended** | 23.11.0 |
| npm | 10 or newer to install, **11 or newer to change dependencies** | 10.9.2 and 11 |
| make, bash, git | any recent version | macOS |

Node.js 23 works, but it is past end of life and `npm ci` prints engine warnings for it.
npm 10.9.2 installs from the lockfile but crashes when it has to resolve this dependency
tree again. To add or update packages with it, use `npx npm@11 install ...`.

## Run it

```bash
make setup
```

```bash
make dev
```

Then open <http://127.0.0.1:5173>. `make backend` and `make frontend` start each half
separately. The API creates and upgrades the development database when it starts.
`make db-init` does only that step.

Settings are optional. To change ports or the database location, copy `.env.example` to
`.env`. By default the database is in R's per-user data directory, outside this repository.

## Test it

```bash
make check
```

That runs everything CI runs except secret scanning. The parts are `make test-backend`,
`make test-frontend`, `make test-e2e`, `make typecheck`, `make lint`, `make contract`,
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
- The API accepts only loopback addresses and has no login. **It is a development server,
  not a production one.**
- The application makes no requests to outside services at runtime.

## Known limitations

- Garmin access has not been verified. No Garmin code exists.
- CI does not check R packages for known vulnerabilities, because the available tool needs
  a third-party account.
- Browser tests cover Chromium only.
