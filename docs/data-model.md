# Data model

## What exists

| Table | Purpose |
|---|---|
| `schema_migrations` | Applied migrations: version, name, checksum, time |
| `app_metadata` | Facts about the file itself. Holds the environment it belongs to |

A database file is stamped with its environment on creation. A process running as another
environment refuses to use it.

Migrations `0002` to `0005` add 31 tables, listed under [tables](#tables) as built. **They hold no real data.**
[Synchronization](integrations/synchronization.md) can fill them, and reading from Garmin is refused in the code until the first
authorized import in M2.6.

## Database design

This page is the entry point. The design was approved in M2.1. Each milestone builds its own part, and needs its own
authorization.

| Document | Answers |
|---|---|
| [Schema](database/schema.md) | Which tables, columns, constraints and indexes? |
| [Samples and laps](database/fit-recordings.md) | Which FIT fields are stored, how, and what do they mean? |
| [Identity and revisions](database/identity-and-revisions.md) | What is the same record? How are changes, hashes, batches and lineage kept? |
| [Measurement dictionary](database/measurement-dictionary.md) | What does a value mean? What if it is missing or invalid? |
| [Privacy and retention](database/privacy-and-retention.md) | What may be stored? How is it deleted? |
| [Operations and recovery](database/operations-and-recovery.md) | How is it written, migrated, backed up and restored? |
| [Acceptance](database/acceptance.md) | How will it be tested? Which milestone builds what? |
| [Open decisions](database/open-decisions.md) | What still needs the owner, or evidence? |
| [Decision 8](decisions/0008-database-architecture.md) | What are the 27 approved decisions? |

## Three layers

```mermaid
flowchart LR
  G[Garmin answer, in memory] --> F[Storage allowlist]
  F --> R[(raw_<br/>what the source reported)]
  R --> N[Normalization with the dictionary]
  N --> C[(core_<br/>what superset understands)]
  M[Manual entry] --> C
  C --> S[R statistics]
  S --> A[(analytics_<br/>what methods infer)]
  R -. source revisions .-> C
  C -. exact versions .-> A
```

One SQLite file holds all three. Raw does not mean unfiltered: privacy comes first. Results never overwrite
observations or mix with them.

| Layer | Can it be rebuilt? |
|---|---|
| Raw | No. Only what Garmin still offers can be read again |
| Canonical | From raw, except manual entries, whose history is kept here |
| Analytical | From the exact versions it used, within the limits of [reproducibility](database/identity-and-revisions.md#analytical-runs) |

## Tables

45 in the design, besides the two above. **Built: M2.2 to M2.5**, except `core_hrv_daily`. The rest is design only.

| Group | Tables | Milestone |
|---|---|---|
| Infrastructure | `meta_sources`, `meta_pipeline_versions`, `meta_ingestion_batches`, `meta_deletions`, `meta_deletion_suppressions` | M2.2 |
| | `meta_metrics` | M2.3 |
| Synchronization | `sync_coordinator`, `sync_runs`, `sync_work`, `sync_requests`, `sync_coverage`, `sync_absence_checks` | M2.5 |
| Raw | `raw_records`, `raw_record_revisions`, `raw_retrievals`, `raw_validations`, `raw_validation_issues` | M2.2 |
| | `raw_sample_blocks` | M2.4 |
| Shared canonical | `core_observations`, `core_observation_versions`, `core_observation_lineage`, `core_measurement_status` | M2.3 |
| Activities | `core_activities`, `core_running_activities` | M2.3 |
| | `core_activity_recordings`, `core_activity_samples`, `core_activity_laps` | M2.4 |
| | `core_recording_checks` | M2.5 |
| Health | `core_daily_health`, `core_sleep_sessions`, `core_body_measurements` | M2.3 |
| | `core_hrv_daily` | [Waits for a stated unit](database/schema.md#differences-from-the-built-tables) |
| Strength | `core_exercise_library`, `core_strength_sessions`, `core_strength_exercises`, `core_strength_sets` | M4 |
| Nutrition | `core_food_library`, `core_nutrition_entries` | M4 |
| Planning | `core_training_plans`, `core_planned_workouts`, `core_workout_links` | M6 |
| Analytical | `analytics_model_versions`, `analytics_runs`, `analytics_run_inputs`, `analytics_results` | M5 |

```mermaid
erDiagram
  core_observations ||--o| core_activities : "is"
  core_activities ||--o| core_running_activities : "extends"
  core_activities ||--o| core_activity_recordings : "recorded as"
  core_activity_recordings ||--o{ core_activity_samples : "has"
  core_activity_recordings ||--o{ core_activity_laps : "has"
  core_observations ||--o| core_daily_health : "is"
  core_observations ||--o| core_sleep_sessions : "is"
  core_observations ||--o| core_hrv_daily : "is"
  core_observations ||--o| core_body_measurements : "is"
```

Health records do not depend on each other. They are joined by date when needed.

```mermaid
erDiagram
  core_observations ||--o| core_strength_sessions : "is"
  core_strength_sessions ||--o{ core_strength_exercises : "in order"
  core_exercise_library ||--o{ core_strength_exercises : "used in"
  core_strength_exercises ||--o{ core_strength_sets : "in order"
  core_activities |o--o| core_strength_sessions : "same workout, optional"
  core_observations ||--o| core_nutrition_entries : "is"
  core_food_library |o--o{ core_nutrition_entries : "copied into"
  core_training_plans |o--o{ core_planned_workouts : "contains"
  core_planned_workouts ||--o{ core_workout_links : "optional"
  core_observations ||--o{ core_workout_links : "optional"
```

Strength, nutrition and planning are provisional. Their milestones may change them.

## Rules for M2

Approved by the owner.

1. **Repeatable.** Reading the same record again creates no duplicate.
2. **Revisions.** A changed record is a new version of the same observation, not a new one.
3. **Transactions.** A failed or partial import leaves the database consistent.
4. **Provenance.** Every canonical value can be traced to its source record.
5. **Reproducible.** Normalization and statistics can be run again with the same result.
6. **Missing data.** Absent, null, invalid and observed stay different.
7. **Time.** Historical time zones and local dates are kept where the source gives them.
8. **Units.** No canonical unit without evidence.
9. **Privacy.** No GPS by default, and no unnecessary identity fields. Storage by allowlist only.
10. **Isolation.** Invalid or unresolved values never silently enter statistics.
11. **Uncertainty.** Provider estimates, ambiguity and unverified abilities stay visible.

## Garmin source records

The adapter returns these in memory. They are its contract with future ingestion and not a
table. Nothing real is stored yet.

| Field | Meaning |
|---|---|
| `source`, `operation`, `schema_reference` | Where it came from and which Garmin schema describes it |
| `source_record_id` | Garmin's identifier as text, or missing. Never invented. HRV and weight have none |
| `retrieved_at_utc` | When superset read it |
| `source_timestamp_utc` | When it happened, only where Garmin states that clearly |
| `source_date` | Garmin's local calendar date |
| `source_updated_at_utc` | Garmin's last change, only in activity details |
| `payload` | Garmin's fields, unconverted. Null and absent remain different |
| `validation_status`, `issues` | Invalid records are kept and marked. Issues name fields, not values |
| `provenance` | Route, requested dates, and names of removed fields |

A list of records also says whether it is `complete`, why reading stopped, and how many
duplicates and invalid records it had.

Mapping to canonical tables is designed in M2. Fields seen in real records, and what is still
unclear about them, are in [Garmin capabilities](integrations/garmin-capabilities.md).

## Provenance

Every value is one of: measured, self-reported, device-estimated, deterministically derived,
model-estimated or forecast. Stored data and the interface must keep these apart. Estimates
never overwrite observations.

## Units

| Quantity | Stored | Displayed at first |
|---|---|---|
| Body and lifting weight | kg | lb |
| Distance, stride length, oscillation | m | mi for runs |
| Speed | m/s | |
| Pace | Not stored. In calculations, s/m | min/mi |
| Duration, ground contact time | s | formatted |
| Elevation | m | ft |
| Energy | kcal | kcal |
| Macronutrients | g | g |
| Heart rate | bpm | bpm |
| Cadence, running | steps/min | steps/min |
| Power | W | W |
| Temperature | °C | |
| HRV | ms | ms |

These are targets for storage. **They say nothing about Garmin's units.** Garmin does not state a unit for HRV, body
composition and others, so those values get no canonical column until that is
[settled](database/measurement-dictionary.md#units).

## Time

| What | Stored as | Notes |
|---|---|---|
| Instant | `2026-01-31T06:00:00Z` | UTC, whole seconds, always this shape, so text order is time order |
| Local time | `2026-01-31T07:00:00` | As the source gave it, never recalculated |
| Local date | `2026-01-31` | The date the observation belongs to. Queries by day use this |
| Zone | `Europe/Paris` | The historical zone, only if the source names it |
| Offset | Seconds from UTC | Local minus UTC, if both are known |
| Sample time | Milliseconds from a stated base | Keeps the recorded precision |

- **Fractions of a second** at record level stay in the raw layer. The canonical value is cut to the second, not rounded.
- **Precision** is stated where it varies. A date without a time gets no invented midnight.
- **Missing zone:** the zone is `NULL`, `zone_basis` says `offset_only` or `none`. The owner's present zone is never used.
- **Disagreement** between zone and offset: both are kept, `zone_basis` is `conflict`, and the zone is not used.
- **The repeated hour** when clocks go back is resolved by the UTC value. Without one it stays ambiguous.
- **A day is not always 24 hours.** Daily records keep the offset at both ends if Garmin gives them.
- **Sleep** keeps the date Garmin assigns, which may differ from the date it began.
- Observation, provider update, upload, retrieval and processing times are separate and never stand in for each other.

R is used to calculate with times. JavaScript receives the text and only formats it.

## Missing values

Missing is `NULL`, never zero, and the [reason](database/measurement-dictionary.md#missing-values) is kept when it is known.
Nothing is imputed silently.
