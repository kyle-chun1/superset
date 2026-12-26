# Data model

## What exists

| Table | Purpose |
|---|---|
| `schema_migrations` | Applied migrations: version, name, checksum, time |
| `app_metadata` | Facts about the file itself. Holds the environment it belongs to |

A database file is stamped with its environment on creation. A process running as another
environment refuses to use it.

## Three layers (planned)

1. **Raw:** original imported observations, source, ingestion time and payload references,
   kept as provider terms allow.
2. **Canonical:** normalized, validated and deduplicated relational records.
3. **Analytical:** derived metrics, model runs, estimates and forecasts with uncertainty.
   These can always be rebuilt from the layers below.

## Conceptual tables (planned)

Names only. Each milestone designs its own columns. Garmin tables wait until M1.3 shows
which fields are really available.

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

Mapping to canonical tables is deferred until M1.3. The field table in
[integrations/garmin.md](integrations/garmin.md) comes from documentation only.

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

## Time

Store absolute times in UTC. Also keep the time zone and local date wherever a day matters,
such as a meal or a night's sleep, so travel does not move past entries to another day.

## Missing values

Missing is `NULL`, never zero. Nothing is imputed silently.

## Deferred

Domain columns, raw payload format, activity-sample storage, optional GPS retention and
source deduplication keys.
