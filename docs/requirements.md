# Requirements

The full approved texts are the [M1.1](milestones/m1.1-specification.md),
[M1.2](milestones/m1.2-specification.md) and [M1.3a](milestones/m1.3a-specification.md)
specifications. This page is the working summary.

## Product scope

None of these domains is implemented yet.

| Domain | Eventual scope |
|---|---|
| Running | Activities, laps, pace, elevation, cadence, heart rate, volume, intensity |
| Cardiovascular fitness | Garmin VO₂ max estimates, aerobic efficiency, endurance trends |
| Recovery | Sleep, resting heart rate, HRV, personal baselines, load and recovery |
| Weight | Weight, waist, body composition, goals, smoothed trends, energy balance |
| Strength | Sets, exercise library, templates, volume, estimated one-rep max |
| Nutrition | Foods, meals, macronutrients, targets, history that edits do not change |
| Scheduling | Read-only Google Calendar, training plans, planned versus completed |
| Forecasting | Weight trend and forecast, prediction intervals, diagnostics |

## Milestones

| Milestone | Objective | Status |
|---|---|---|
| M0 | Feasibility and architecture | Complete |
| M1.1 | Repository and engineering foundation | Complete |
| M1.2 | Official Garmin integration foundation, with mocked tests | Complete |
| M1.3 | Live Garmin acceptance, by the owner | [In progress](milestones/m1.3-progress.md) |
| M1.3a | Historical dates for the live check, with synthetic tests | In review |
| M2 | Database and ingestion | Not authorized |
| M3 | Core dashboard and visualizations | Not authorized |
| M4 | Strength, nutrition and body logging | Not authorized |
| M5 | Statistical engine and forecasting | Not authorized |
| M6 | Google Calendar and training plans | Not authorized |
| M7 | Production acceptance, security and deployment | Not authorized |

Mocked Garmin tests never stand in for live acceptance.

## Engineering requirements

- Pinned, reproducible dependencies for both halves.
- Automated tests and CI for every change, on synthetic data.
- An accessible, responsive interface with explicit loading, error, empty and missing states.
- A documented API contract.
- No runtime dependency on outside services beyond the approved integrations.

## Garmin constraints

- Use only Garmin's official Personal API, subject to eligibility and its terms:
  <https://developer.garmin.com/gc-developer-program/personal/personal-api/>
- The account can use the API (owner-reported). Historical access and available fields are
  **unverified**.
- No unofficial scraping, guessed endpoints or requested passwords.

## Non-goals

AI coaching, MCP, LLM APIs, GPU requirements, gamification, streaks, motivational
notifications, composite fitness or readiness scores, commercialization, multiple users,
social features, advertising, third-party telemetry, commercial food databases, meal
recognition, barcode scanning in the first release, native mobile apps, public exposure,
microservices and paid hosting.
