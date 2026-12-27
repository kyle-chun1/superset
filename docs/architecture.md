# Architecture

Approved in M0. Changes need the owner's approval. Sections marked *Planned* describe
nothing that exists yet.

## Shape

Superset is a modular monolith: one R backend, one React frontend, one SQLite file.

```
Garmin Personal API ┐
Google Calendar API ┼─> adapters and validation ─> raw data ─> canonical data
Manual logging      ┘                                               │
                                                                    v
React dashboard <─ Plumber REST API <─ analytical results <─ R statistics
```

*Built:* the dashboard shell, the REST API, the SQLite layer, and the Garmin adapter up to
validated records. The adapter is tested with synthetic responses, the owner has checked it against
Garmin, and the running application does not use it yet.
*Planned:* everything else in the diagram. The three data layers and their rules are in the
[data model](data-model.md#three-layers). Their database design needs the owner's
approval before it is built. It is proposed and in review.

## Stack

| Concern | Choice |
|---|---|
| Frontend | React, TypeScript, Vite, Apache ECharts |
| Backend and statistics | R, Plumber |
| Database | SQLite through DBI and RSQLite |
| Outgoing HTTP | httr2 |
| Contract | OpenAPI 3.1 |
| Dependencies | renv and npm lockfiles |
| Tests | testthat, Vitest, React Testing Library, Playwright |
| CI | GitHub Actions |
| Production (*planned*) | systemd, Caddy, Tailscale |

## Backend

| Path | Responsibility |
|---|---|
| `plumber.R` | Entry point: configuration, migrations, server |
| `R/config.R` | Reads and validates every setting |
| `R/api/` | Routes, handlers, error responses |
| `R/services/` | Application logic called by handlers |
| `R/database/` | Connections, transactions, migrations |
| `R/persistence/` | From a provider's answer to stored raw revisions: parsing, storage allowlist, serialization, identity, validation, batches |
| `R/normalization/` | From stored revisions to canonical observations: dictionary, conversions, comparison of sources, versions |
| `definitions/` | Versioned rules as data. A version that was used is never edited |
| `R/analytics/` (*planned, M5*) | Statistical functions that take data and return results, with no HTTP or SQL |
| `R/integrations/garmin/` | Garmin adapter, below |
| `R/recordings/` | Original activity files: private folder, decoding process, and the owner's check |
| `decoder/` | JavaScript that reads one archive and its FIT files in a restricted process ([decision 9](decisions/0009-fit-decoder.md)) |
| `garmin_check.R` | Live check for the owner to run, with at most 7 days of history |
| `garmin_fit_check.R` | Live check of at most three original files, for the owner to run ([guide](integrations/garmin-files.md)) |

Requests open their own database connection and always close it.

### Garmin adapter

```
settings ─> key file ─> token manager ─> transport ─> operations ─> source records ─> (M2: storage)
```

| File | Responsibility |
|---|---|
| `credentials.R` | Checks and reads the key file |
| `tokens.R` | Exchanges the key and keeps the token in memory |
| `transport.R` | One HTTPS request to one fixed host, time and size limits, retries |
| `client.R` | Adds the token, replays once after a 401, parses JSON |
| `operations.R` | The documented routes, date and paging rules |
| `files.R` | The one route for original files. Never retried |
| `records.R` | Removes location and identity, validates, records provenance |
| `errors.R` | The fixed list of failures and their safe messages |
| `status.R` | What Settings may show |
| `check_arguments.R`, `check.R` | The live check: its command line, reads and report |
| `documented_fields.R` | The field names the report may print |

It has no database, server or frontend dependency. Reasons are in
[decision 5](decisions/0005-garmin-adapter.md), and Garmin's own rules are in
[integrations/garmin.md](integrations/garmin.md). Storage and scheduling are deferred to M2.

## Frontend

| Path | Responsibility |
|---|---|
| `src/navigation.ts` | The nine destinations and the planned-module descriptions |
| `src/api/` | The API client and types generated from the contract |
| `src/hooks/` | Theme and backend state |
| `src/components/`, `src/pages/` | Shared interface and pages |
| `src/features/` | Code for one domain. Today only the synthetic demonstration |
| `src/styles/tokens.css` | Every color, for both themes |

The frontend formats values and converts display units. It never computes canonical metrics.
In development, Vite proxies `/api` to the backend, so the browser sees one origin and the
API needs no CORS.

## Design

Neutral surfaces with one blue accent, Inter (bundled, SIL Open Font License), tabular
numerals in tables, and few decorations. Charts show units and draw missing days as gaps.
Status is never shown by color alone. The sidebar becomes a menu below 700 px.

## Performance targets

These are goals for the finished application, not measurements.

| Metric | Target |
|---|---|
| Dashboard load, warm / cold | 1 s / 2.5 s |
| Ordinary API query, p95 | 200 ms |
| Ordinary indexed database query, 20 million samples stored | [100 ms](database/acceptance.md#performance) |
| Logging confirmation | 500 ms |
| Standard / expensive analysis | 1 s / 10 s |
| Incremental synchronization | 60 s, excluding external delays |
| Startup | 15 s |
| Idle memory | 500 MB |
| GPU | None |

Future benchmark fixtures: empty, 30 days, one year, five years, and millions of activity
samples.
