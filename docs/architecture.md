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

*Built in M1.1:* the dashboard shell, the REST API with one endpoint, and the SQLite layer.
*Planned:* everything else in the diagram.

## Stack

| Concern | Choice |
|---|---|
| Frontend | React, TypeScript, Vite, Apache ECharts |
| Backend and statistics | R, Plumber |
| Database | SQLite through DBI and RSQLite |
| Outgoing HTTP | httr2 (*planned, first needed in M1.2*) |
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
| `R/analytics/` (*planned, M5*) | Statistical functions that take data and return results, with no HTTP or SQL |
| `R/integrations/` (*planned, M1.2*) | Source adapters |

Requests open their own database connection and always close it.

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
| Logging confirmation | 500 ms |
| Standard / expensive analysis | 1 s / 10 s |
| Incremental synchronization | 60 s, excluding external delays |
| Startup | 15 s |
| Idle memory | 500 MB |
| GPU | None |

Future benchmark fixtures: empty, 30 days, one year, five years, and millions of activity
samples.
