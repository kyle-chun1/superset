# Requirements

The full approved texts are the [M1.1](milestones/m1.1-specification.md),
[M1.2](milestones/m1.2-specification.md), [M1.3a](milestones/m1.3a-specification.md),
[M1.3b](milestones/m1.3b-specification.md) and [M2.1](milestones/m2.1-specification.md) specifications. This page is the working summary.
Specifications and reports in `milestones/` are history: each describes its own time and is not updated. What holds now is in the
[roadmap](roadmap.md) and in the pages about each part.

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

See the [roadmap](roadmap.md).

## Engineering requirements

- Pinned, reproducible dependencies for both halves.
- Automated tests and CI for every change, on synthetic data.
- An accessible, responsive interface with explicit loading, error, empty and missing states.
- A documented API contract.
- No runtime dependency on outside services beyond the approved integrations.

## Garmin constraints

- Use only Garmin's official Personal API, subject to eligibility and its terms:
  <https://developer.garmin.com/gc-developer-program/personal/personal-api/>
- The account can use the API, and past activities and daily summaries were read (owner-reported).
  Sleep, HRV and weight have not been seen with real records. See
  [Garmin capabilities](integrations/garmin-capabilities.md).
- No unofficial scraping, guessed endpoints or requested passwords.

## Data policies approved for M2

They do not permit storage before it is authorized. The 27 approved database decisions are in
[decision 8](decisions/0008-database-architecture.md).

- Keep private activity names and descriptions. Do not keep GPS by default.
- Exclude the owner's profile, other people's comments and likes, and identity fields that no
  approved feature needs.
- No outside analytics or AI processing of private fitness data.
- Store only fields on an allowlist, checked by full path.
- Prioritize investigating original activity files and FIT decoding. Delete the files after processing.
- Keep data indefinitely, with deletion by the owner. Keep logs 30 days and backups 90 days.
- Data rules, such as provenance and missing values, are in the [data model](data-model.md#rules-for-m2).

## Non-goals

AI coaching, MCP, LLM APIs, GPU requirements, gamification, streaks, motivational
notifications, composite fitness or readiness scores, commercialization, multiple users,
social features, advertising, third-party telemetry, commercial food databases, meal
recognition, barcode scanning in the first release, native mobile apps, public exposure,
microservices and paid hosting.
