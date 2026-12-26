# Data model

## What exists

| Table | Purpose |
|---|---|
| `schema_migrations` | Applied migrations: version, name, checksum, time |
| `app_metadata` | Facts about the file itself. Holds the environment it belongs to |

A database file is stamped with its environment on creation. A process running as another
environment refuses to use it.

## Three layers (approved, not built)

| Layer | Answers | Holds |
|---|---|---|
| **Raw** | What did the source report? | Privacy-filtered payloads, identifiers, retrieval time, hash, validation status, revisions, batch |
| **Canonical** | What does Superset understand it to mean? | Normalized, validated and deduplicated records |
| **Analytical** | What do statistical methods infer? | Derived metrics, model runs, estimates and forecasts with uncertainty and versions. Can always be rebuilt |

Raw does not mean unfiltered: privacy comes before keeping what a provider sent. Results never
overwrite observations or mix with them.

Tables, keys and constraints are designed in M2.1 and need the owner's approval before any are
built. See the [roadmap](roadmap.md#m2).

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
9. **Privacy.** No GPS by default, and no unnecessary identity fields.
10. **Isolation.** Invalid or unresolved values never silently enter statistics.
11. **Uncertainty.** Provider estimates, ambiguity and unverified abilities stay visible.

## Conceptual tables (planned)

Names only. Each milestone designs its own columns.

| Domain | Tables |
|---|---|
| Running | activities, activity_laps, activity_samples |
| Cardiovascular | cardio_observations |
| Recovery | daily_health, sleep_sessions, sleep_stages |
| Body | body_measurements |
| Strength | exercises, exercise_muscles, strength_sessions, strength_sets |
| Nutrition | foods, meals, meal_items, nutrition_targets |
| Scheduling | calendar_events, training_plans, planned_sessions, session_links |
| Analytics | model_runs, metric_estimates, forecasts |
| System | user_settings, goals, data_sources, raw_records, sync_runs, sync_state |

## Garmin source records

The adapter returns these in memory. They are its contract with future ingestion and not a
table. Nothing is stored yet.

| Field | Meaning |
|---|---|
| `source`, `operation`, `schema_reference` | Where it came from and which Garmin schema describes it |
| `source_record_id` | Garmin's identifier as text, or missing. Never invented. HRV and weight have none |
| `retrieved_at_utc` | When Superset read it |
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
| Running distance | m | mi |
| Pace | s/km | min/mi |
| Duration | s | formatted |
| Elevation | m | ft |
| Energy | kcal | kcal |
| Macronutrients | g | g |
| Heart rate | bpm | bpm |
| HRV | ms | ms |

These are targets. Garmin does not state a unit for HRV or body composition, so those values get no
canonical unit until that is settled.

## Time

Store absolute times in UTC. Also keep the time zone and local date wherever a day matters,
such as a meal or a night's sleep, so travel does not move past entries to another day.

## Missing values

Missing is `NULL`, never zero. Nothing is imputed silently.

## Deferred

Domain columns, raw payload format, activity-sample storage, optional GPS retention and
source deduplication keys.
