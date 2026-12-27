# Schema

The design approved in M2.1. **Tables marked M2.2 and M2.3 [below](#table-properties) are built**, and the migrations in
`backend/migrations/` are the authority for them. The others are design only. The entry point is the
[data model](../data-model.md), and the reasons are in [decision 8](../decisions/0008-database-architecture.md).

The SQL is illustrative. It was run once in an in-memory database to check that it is valid. Each milestone writes its own migration and may adjust provisional columns.

### Differences from the built tables

| Design | Built | Reason |
|---|---|---|
| `core_hrv_daily` | Not created | Garmin states no unit for any HRV value, and no real record was seen. An empty table would claim more than is known. The records are kept in the raw layer |
| `core_sleep_sessions.provider_score` | Left out | The approved allowlist does not store the score |
| `core_body_measurements`: `time_zone`, `waist_m`, `method`, `notes` | Left out | Garmin gives none of them. Manual entry is M4 |
| `core_activities.start_local`, `local_date` | May be `NULL` | The design required them. Under the owner's later decision [OD-06](open-decisions.md#od-06), two forms that disagree on the start give no value |

## Conventions

**Column classes.** Every column ends with one.

| Class | Meaning |
|---|---|
| `[R]` | Required and supported |
| `[O]` | Optional and supported. Garmin documents the unit, or none is needed |
| `[P]` | Provisional. The owning milestone may change it |
| `[D]` | Deferred to a later milestone. Shown as a comment, not created |
| `[U]` | Unresolved, waiting for evidence. Shown as a comment, not created. The value stays in the raw layer |

`[O]` does not mean verified. No Garmin unit has been compared with a real value yet.

**Storage types.** Every table is `STRICT`. The installed SQLite 3.54.1 (RSQLite 3.54.1) supports it, and
the existing tables already use it.

| Kind | Stored as | Notes |
|---|---|---|
| Internal key | `INTEGER PRIMARY KEY` | Never shown to a provider, never used across databases |
| Provider identifier | `TEXT` | Exact at any size |
| Measurement | `REAL` | Counts are `INTEGER` |
| True or false | `INTEGER` with `CHECK (x IN (0, 1))` | |
| Instant | `TEXT`, `YYYY-MM-DDTHH:MM:SSZ` | See [time](../data-model.md#time) |
| Local time | `TEXT`, `YYYY-MM-DDTHH:MM:SS`, no `Z` | |
| Local date | `TEXT`, `YYYY-MM-DD` | |
| JSON | `TEXT` in UTF-8 | |

**Constraints.** Facts found by testing the installed versions, which the write code must respect:

- A `CHECK` that evaluates to `NULL` passes. `CHECK (d = date(d))` accepts the text `garbage`. The
  checks below use `IS`, which rejects it and still allows `NULL`. `NOT NULL` is always written out.
- RSQLite stores `NaN` as `NULL` without a message. Code must reject `NaN` first, or a failure would look
  like missing data.
- `STRICT` still turns the text `'12.5'` into a number, and `REAL` accepts infinity. Types and finite
  values are therefore validated in R before writing.
- Checks cover structural impossibilities only, such as a negative duration. Unusual values are allowed.
  Elevation can be negative.
- Foreign keys are off by default in SQLite. The connection code turns them on and verifies it.

**Observations.** `core_observations` is the parent of every canonical record. A child table repeats the
domain as a constant and refers to both columns. This lets lineage, missing-value status and statistics
refer to any kind of record with a real foreign key.

**Deleting.** `ON DELETE CASCADE` is used only where a child has no meaning without its parent. Elsewhere
SQLite refuses, so data can be removed only by the
[deletion procedure](privacy-and-retention.md#deletion).

## Existing tables

`schema_migrations` and `app_metadata` stay as they are. The specification suggests
`meta_schema_migrations`, but renaming would need the runner to change how it finds its own history, for no
benefit.

## Infrastructure

```sql
CREATE TABLE meta_sources (
  source_id    INTEGER PRIMARY KEY,                                  -- [R]
  source_key   TEXT NOT NULL UNIQUE CHECK (source_key <> ''),        -- [R] 'garmin', 'manual'
  kind         TEXT NOT NULL CHECK (kind IN ('provider', 'manual')), -- [R]
  created_at   TEXT NOT NULL CHECK (created_at IS strftime('%Y-%m-%dT%H:%M:%SZ', created_at)) -- [R]
) STRICT;

-- One row for each combination of rules used to process data.
CREATE TABLE meta_pipeline_versions (
  pipeline_version_id   INTEGER PRIMARY KEY,  -- [R]
  privacy_policy        TEXT NOT NULL,        -- [R]
  serialization         TEXT NOT NULL,        -- [R]
  validation            TEXT NOT NULL,        -- [R]
  dictionary            TEXT NOT NULL,        -- [R] 'none' until M2.3
  normalization         TEXT NOT NULL,        -- [R] 'none' until M2.3
  definitions_sha256    TEXT NOT NULL CHECK (length(definitions_sha256) = 64), -- [R] of the definition files
  first_used_at         TEXT NOT NULL CHECK (first_used_at IS strftime('%Y-%m-%dT%H:%M:%SZ', first_used_at)), -- [R]
  UNIQUE (privacy_policy, serialization, validation, dictionary, normalization)
) STRICT;

-- Loaded from the measurement dictionary. Lets other tables name a metric with a foreign key.
CREATE TABLE meta_metrics (
  metric_key  TEXT PRIMARY KEY,                -- [R]
  domain      TEXT NOT NULL,                   -- [R]
  since       TEXT NOT NULL,                   -- [R] first dictionary version with it
  retired_in  TEXT,                            -- [O]
  UNIQUE (metric_key, domain)
) STRICT, WITHOUT ROWID;

-- One bounded read: one operation and one window of dates.
CREATE TABLE meta_ingestion_batches (
  batch_id             INTEGER PRIMARY KEY,                              -- [R]
  source_id            INTEGER NOT NULL REFERENCES meta_sources,         -- [R]
  operation            TEXT NOT NULL,                                    -- [R]
  window_start         TEXT CHECK (window_start IS date(window_start)),  -- [O] none for single activities
  window_end           TEXT CHECK (window_end IS date(window_end)),      -- [O]
  state                TEXT NOT NULL CHECK (state IN
    ('running', 'complete', 'partial', 'failed', 'cancelled', 'interrupted')), -- [R]
  stop_reason          TEXT,                                             -- [O] fixed codes only
  started_at           TEXT NOT NULL CHECK (started_at IS strftime('%Y-%m-%dT%H:%M:%SZ', started_at)), -- [R]
  last_progress_at     TEXT NOT NULL CHECK (last_progress_at IS strftime('%Y-%m-%dT%H:%M:%SZ', last_progress_at)), -- [R]
  finished_at          TEXT CHECK (finished_at IS strftime('%Y-%m-%dT%H:%M:%SZ', finished_at)), -- [O]
  pages_committed      INTEGER NOT NULL DEFAULT 0 CHECK (pages_committed >= 0),      -- [R]
  records_received     INTEGER NOT NULL DEFAULT 0 CHECK (records_received >= 0),     -- [R]
  records_unchanged    INTEGER NOT NULL DEFAULT 0 CHECK (records_unchanged >= 0),    -- [R]
  revisions_added      INTEGER NOT NULL DEFAULT 0 CHECK (revisions_added >= 0),      -- [R]
  records_quarantined  INTEGER NOT NULL DEFAULT 0 CHECK (records_quarantined >= 0),  -- [R]
  records_suppressed   INTEGER NOT NULL DEFAULT 0 CHECK (records_suppressed >= 0),   -- [R]
  unlisted_fields      INTEGER NOT NULL DEFAULT 0 CHECK (unlisted_fields >= 0),      -- [R] count, never names
  CHECK ((state = 'running') = (finished_at IS NULL)),
  CHECK ((window_start IS NULL) = (window_end IS NULL)),
  CHECK (window_start IS NULL OR window_start <= window_end)
) STRICT;
-- At most one running batch for each kind of data, even with two processes.
CREATE UNIQUE INDEX meta_batches_one_running
  ON meta_ingestion_batches (source_id, operation) WHERE state = 'running';
CREATE INDEX meta_batches_history ON meta_ingestion_batches (source_id, operation, started_at);

CREATE TABLE meta_sync_checkpoints (
  source_id        INTEGER NOT NULL REFERENCES meta_sources,                  -- [P]
  operation        TEXT NOT NULL,                                             -- [P]
  covered_from     TEXT NOT NULL CHECK (covered_from IS date(covered_from)),  -- [P]
  covered_through  TEXT NOT NULL CHECK (covered_through IS date(covered_through)), -- [P]
  last_batch_id    INTEGER NOT NULL REFERENCES meta_ingestion_batches,        -- [P]
  PRIMARY KEY (source_id, operation),
  CHECK (covered_from <= covered_through)
) STRICT, WITHOUT ROWID;

CREATE TABLE meta_deletions (
  deletion_id   TEXT PRIMARY KEY CHECK (length(deletion_id) = 36),  -- [R] random UUID, also in the ledger
  cause         TEXT NOT NULL CHECK (cause IN ('owner_request', 'privacy_policy')), -- [R]
  requested_at  TEXT NOT NULL CHECK (requested_at IS strftime('%Y-%m-%dT%H:%M:%SZ', requested_at)), -- [R]
  completed_at  TEXT CHECK (completed_at IS strftime('%Y-%m-%dT%H:%M:%SZ', completed_at)) -- [O]
) STRICT, WITHOUT ROWID;

-- What must not come back.
CREATE TABLE meta_deletion_suppressions (
  source_id     INTEGER NOT NULL REFERENCES meta_sources,   -- [R]
  domain        TEXT NOT NULL,                              -- [R]
  identity_key  TEXT NOT NULL,                              -- [R] the same key as below
  deletion_id   TEXT NOT NULL REFERENCES meta_deletions,    -- [R]
  PRIMARY KEY (source_id, domain, identity_key)
) STRICT, WITHOUT ROWID;
```

`meta_artifacts` is not proposed. No binary artifact is authorized for keeping: original FIT files are
deleted after processing. If one is approved later, the table holds a relative path, SHA-256, size,
the source revision and a deletion state.

## Raw layer

```sql
-- One logical record at the source, for one operation.
CREATE TABLE raw_records (
  raw_record_id        INTEGER PRIMARY KEY,                       -- [R]
  source_id            INTEGER NOT NULL REFERENCES meta_sources,  -- [R]
  operation            TEXT NOT NULL,                             -- [R]
  domain               TEXT NOT NULL,                             -- [R]
  identity_key         TEXT NOT NULL CHECK (
    identity_key GLOB 'id:?*' OR identity_key GLOB 'date:?*' OR identity_key GLOB 'time:?*'
    OR identity_key GLOB 'new:?*' OR identity_key GLOB 'unresolved:?*'), -- [R]
  current_revision_id  INTEGER,                                   -- [R] empty only inside a transaction
  UNIQUE (source_id, operation, identity_key),
  FOREIGN KEY (raw_record_id, current_revision_id)
    REFERENCES raw_record_revisions (raw_record_id, raw_revision_id)
) STRICT;
CREATE INDEX raw_records_entity ON raw_records (source_id, domain, identity_key);

-- One occurrence of changed content. Never updated.
CREATE TABLE raw_record_revisions (
  raw_revision_id        INTEGER PRIMARY KEY,                                          -- [R]
  raw_record_id          INTEGER NOT NULL REFERENCES raw_records ON DELETE CASCADE,    -- [R]
  revision_number        INTEGER NOT NULL CHECK (revision_number >= 1),                -- [R] order of saving
  change_cause           TEXT NOT NULL CHECK (change_cause IN
    ('initial', 'provider', 'policy', 'serialization', 'undetermined', 'redaction')),  -- [R]
  arrival                TEXT NOT NULL CHECK (arrival IN ('in_order', 'late')),        -- [R]
  first_retrieved_at     TEXT NOT NULL CHECK (first_retrieved_at IS strftime('%Y-%m-%dT%H:%M:%SZ', first_retrieved_at)), -- [R]
  source_updated_at_utc  TEXT CHECK (source_updated_at_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', source_updated_at_utc)), -- [O]
  schema_reference       TEXT NOT NULL,                                                -- [R]
  pipeline_version_id    INTEGER NOT NULL REFERENCES meta_pipeline_versions,           -- [R]
  payload_sha256         TEXT NOT NULL CHECK (length(payload_sha256) = 64),            -- [R]
  payload                TEXT NOT NULL CHECK (json_valid(payload)),                    -- [R] filtered, serialized
  UNIQUE (raw_record_id, revision_number),
  UNIQUE (raw_record_id, raw_revision_id)
) STRICT;

-- One sighting of a revision by one batch. Also for unchanged content.
CREATE TABLE raw_retrievals (
  raw_revision_id   INTEGER NOT NULL REFERENCES raw_record_revisions ON DELETE CASCADE, -- [R]
  batch_id          INTEGER NOT NULL REFERENCES meta_ingestion_batches,                 -- [R]
  retrieved_at_utc  TEXT NOT NULL CHECK (retrieved_at_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', retrieved_at_utc)), -- [R]
  PRIMARY KEY (raw_revision_id, batch_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX raw_retrievals_batch ON raw_retrievals (batch_id);

-- The result of checking one revision with one set of rules.
CREATE TABLE raw_validations (
  raw_validation_id    INTEGER PRIMARY KEY,                                               -- [R]
  raw_revision_id      INTEGER NOT NULL REFERENCES raw_record_revisions ON DELETE CASCADE, -- [R]
  pipeline_version_id  INTEGER NOT NULL REFERENCES meta_pipeline_versions,                -- [R]
  outcome              TEXT NOT NULL CHECK (outcome IN ('valid', 'partial', 'quarantined')), -- [R]
  validated_at         TEXT NOT NULL CHECK (validated_at IS strftime('%Y-%m-%dT%H:%M:%SZ', validated_at)), -- [R]
  UNIQUE (raw_revision_id, pipeline_version_id)
) STRICT;
CREATE INDEX raw_validations_problems ON raw_validations (outcome) WHERE outcome <> 'valid';

CREATE TABLE raw_validation_issues (
  raw_validation_id  INTEGER NOT NULL REFERENCES raw_validations ON DELETE CASCADE, -- [R]
  field_path         TEXT NOT NULL,  -- [R] an allowlisted path, or '' for the whole record
  issue_code         TEXT NOT NULL,  -- [R] a fixed code, never text from a provider
  PRIMARY KEY (raw_validation_id, field_path, issue_code)
) STRICT, WITHOUT ROWID;

-- M2.4. Samples and laps decoded from one original file, after privacy filtering.
-- Changes to this and the core_activity_ tables below are proposed in fit-recordings.md.
CREATE TABLE raw_sample_blocks (
  raw_revision_id  INTEGER NOT NULL REFERENCES raw_record_revisions ON DELETE CASCADE, -- [P]
  block_kind       TEXT NOT NULL CHECK (block_kind IN ('samples', 'laps')),            -- [P]
  row_count        INTEGER NOT NULL CHECK (row_count >= 0),                            -- [P]
  encoding         TEXT NOT NULL,                                                      -- [P]
  content_sha256   TEXT NOT NULL CHECK (length(content_sha256) = 64),                  -- [P] before compression
  content          BLOB NOT NULL,                                                      -- [P]
  PRIMARY KEY (raw_revision_id, block_kind)
) STRICT;
```

## Canonical: shared

```sql
CREATE TABLE core_observations (
  observation_id      INTEGER PRIMARY KEY,                       -- [R]
  domain              TEXT NOT NULL CHECK (domain IN
    ('activity', 'daily_health', 'sleep', 'hrv_daily', 'body_measurement',
     'strength_session', 'nutrition_entry')),                    -- [R]
  source_id           INTEGER NOT NULL REFERENCES meta_sources,  -- [R]
  identity_key        TEXT NOT NULL CHECK (
    identity_key GLOB 'id:?*' OR identity_key GLOB 'date:?*'
    OR identity_key GLOB 'time:?*' OR identity_key GLOB 'new:?*'), -- [R] never 'unresolved:'
  current_version_id  INTEGER,                                   -- [R] empty only inside a transaction
  UNIQUE (source_id, domain, identity_key),
  UNIQUE (observation_id, domain),
  FOREIGN KEY (observation_id, current_version_id)
    REFERENCES core_observation_versions (observation_id, observation_version_id)
) STRICT;

-- Every interpretation an observation has had. Never updated.
CREATE TABLE core_observation_versions (
  observation_version_id  INTEGER PRIMARY KEY,                                             -- [R]
  observation_id          INTEGER NOT NULL REFERENCES core_observations ON DELETE CASCADE, -- [R]
  version_number          INTEGER NOT NULL CHECK (version_number >= 1),                    -- [R]
  cause                   TEXT NOT NULL CHECK (cause IN
    ('initial', 'source_revision', 'rules_changed', 'identity_resolved', 'owner_edit', 'redaction')), -- [R]
  pipeline_version_id     INTEGER NOT NULL REFERENCES meta_pipeline_versions,              -- [R]
  created_at              TEXT NOT NULL CHECK (created_at IS strftime('%Y-%m-%dT%H:%M:%SZ', created_at)), -- [R]
  snapshot_sha256         TEXT NOT NULL CHECK (length(snapshot_sha256) = 64),              -- [R]
  snapshot                TEXT NOT NULL CHECK (json_valid(snapshot)),                      -- [R] values and statuses
  UNIQUE (observation_id, version_number),
  UNIQUE (observation_id, observation_version_id)
) STRICT;

CREATE TABLE core_observation_lineage (
  observation_version_id  INTEGER NOT NULL REFERENCES core_observation_versions ON DELETE CASCADE, -- [R]
  raw_revision_id         INTEGER NOT NULL REFERENCES raw_record_revisions,                        -- [R]
  PRIMARY KEY (observation_version_id, raw_revision_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX core_lineage_revision ON core_observation_lineage (raw_revision_id);

-- Why a value is NULL in the current version. No row for ordinary values.
CREATE TABLE core_measurement_status (
  observation_id   INTEGER NOT NULL,          -- [R]
  metric_key       TEXT NOT NULL,             -- [R]
  domain           TEXT NOT NULL,             -- [R]
  status           TEXT NOT NULL CHECK (status IN
    ('absent', 'source_null', 'invalid', 'unresolved', 'not_applicable', 'unknown')), -- [R]
  reason_code      TEXT NOT NULL,             -- [R] a fixed code, such as 'source_disagreement'
  raw_revision_id  INTEGER REFERENCES raw_record_revisions, -- [O]
  PRIMARY KEY (observation_id, metric_key),
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE,
  FOREIGN KEY (metric_key, domain) REFERENCES meta_metrics (metric_key, domain)
) STRICT, WITHOUT ROWID;
CREATE INDEX core_status_metric ON core_measurement_status (metric_key, status);
CREATE INDEX core_status_revision ON core_measurement_status (raw_revision_id);
```

## Canonical: activities

```sql
CREATE TABLE core_activities (
  observation_id     INTEGER PRIMARY KEY,                                               -- [R]
  domain             TEXT NOT NULL DEFAULT 'activity' CHECK (domain = 'activity'),      -- [R]
  external_id        TEXT,                                                              -- [O]
  activity_type      TEXT NOT NULL,                                                     -- [R] 'unknown' if unmapped
  source_type_key    TEXT,                                                              -- [O]
  name               TEXT,                                                              -- [O] private
  description        TEXT,                                                              -- [O] private
  start_utc          TEXT CHECK (start_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', start_utc)),       -- [O]
  end_utc            TEXT CHECK (end_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', end_utc)),           -- [P]
  start_local        TEXT NOT NULL CHECK (start_local IS strftime('%Y-%m-%dT%H:%M:%S', start_local)), -- [R]
  local_date         TEXT NOT NULL CHECK (local_date = substr(start_local, 1, 10)),     -- [R]
  time_zone          TEXT,                                                              -- [O] IANA name
  utc_offset_s       INTEGER CHECK (utc_offset_s BETWEEN -86400 AND 86400),             -- [O]
  zone_basis         TEXT NOT NULL CHECK (zone_basis IN
    ('source_zone', 'offset_only', 'none', 'conflict')),                                -- [R]
  duration_s         REAL CHECK (duration_s >= 0),                                      -- [O]
  moving_duration_s  REAL CHECK (moving_duration_s >= 0),                               -- [O]
  elapsed_duration_s REAL CHECK (elapsed_duration_s >= 0),                              -- [O]
  distance_m         REAL CHECK (distance_m >= 0),                                      -- [O]
  elevation_gain_m   REAL CHECK (elevation_gain_m >= 0),                                -- [O]
  elevation_loss_m   REAL CHECK (elevation_loss_m >= 0),                                -- [O]
  avg_elevation_m    REAL,                                                              -- [O]
  min_elevation_m    REAL,                                                              -- [O]
  max_elevation_m    REAL,                                                              -- [O]
  avg_speed_mps      REAL CHECK (avg_speed_mps >= 0),                                   -- [O] Garmin's average
  max_speed_mps      REAL CHECK (max_speed_mps >= 0),                                   -- [O]
  avg_hr_bpm         REAL CHECK (avg_hr_bpm > 0),                                       -- [O]
  min_hr_bpm         REAL CHECK (min_hr_bpm > 0),                                       -- [O]
  max_hr_bpm         REAL CHECK (max_hr_bpm > 0),                                       -- [O]
  energy_kcal        REAL CHECK (energy_kcal >= 0),                                     -- [O] estimate
  basal_energy_kcal  REAL CHECK (basal_energy_kcal >= 0),                               -- [O] estimate
  lap_count          INTEGER CHECK (lap_count >= 0),                                    -- [O]
  is_manual          INTEGER CHECK (is_manual IN (0, 1)),                               -- [P]
  is_trimmed         INTEGER CHECK (is_trimmed IN (0, 1)),                              -- [P]
  elevation_corrected INTEGER CHECK (elevation_corrected IN (0, 1)),                    -- [P]
  -- training_load, aerobic_effect, anaerobic_effect: [U] Garmin's scales, no definition stated
  -- vo2max_estimate: [U] no unit stated
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE
) STRICT;
CREATE INDEX core_activities_date ON core_activities (local_date);
CREATE INDEX core_activities_type_date ON core_activities (activity_type, local_date);

CREATE TABLE core_running_activities (
  observation_id            INTEGER PRIMARY KEY REFERENCES core_activities ON DELETE CASCADE, -- [R]
  avg_cadence_spm           REAL CHECK (avg_cadence_spm >= 0),            -- [O] steps/min, both feet
  max_cadence_spm           REAL CHECK (max_cadence_spm >= 0),            -- [O]
  avg_stride_length_m       REAL CHECK (avg_stride_length_m >= 0),        -- [O] from cm
  avg_ground_contact_s      REAL CHECK (avg_ground_contact_s >= 0),       -- [O] from ms
  avg_vertical_oscillation_m REAL CHECK (avg_vertical_oscillation_m >= 0), -- [O] from cm
  avg_grade_adjusted_speed_mps REAL CHECK (avg_grade_adjusted_speed_mps >= 0), -- [O]
  avg_power_w               REAL CHECK (avg_power_w >= 0),                -- [O] method not stated
  max_power_w               REAL CHECK (max_power_w >= 0),                -- [O]
  normalized_power_w        REAL CHECK (normalized_power_w >= 0)          -- [O]
  -- avg_vertical_ratio: [U] no unit stated
  -- fastest-split times: [D] M5 decides whether Garmin's or Superset's are used
) STRICT;

CREATE TABLE core_activity_samples (
  observation_id   INTEGER NOT NULL REFERENCES core_activities ON DELETE CASCADE, -- [P]
  sample_sequence  INTEGER NOT NULL CHECK (sample_sequence >= 1),                 -- [P] order in the file
  offset_ms        INTEGER,                                                       -- [P] from the time base
  hr_bpm           REAL CHECK (hr_bpm > 0),                                       -- [P]
  speed_mps        REAL CHECK (speed_mps >= 0),                                   -- [P]
  cadence_spm      REAL CHECK (cadence_spm >= 0),                                 -- [P]
  power_w          REAL CHECK (power_w >= 0),                                     -- [P]
  distance_m       REAL CHECK (distance_m >= 0),                                  -- [P] cumulative
  elevation_m      REAL,                                                          -- [P]
  PRIMARY KEY (observation_id, sample_sequence)
) STRICT, WITHOUT ROWID;

-- The time base and decoding facts for an activity's samples and laps.
CREATE TABLE core_activity_recordings (
  observation_id    INTEGER PRIMARY KEY REFERENCES core_activities ON DELETE CASCADE,  -- [P]
  time_base_utc     TEXT CHECK (time_base_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', time_base_utc)), -- [P]
  time_resolution_ms INTEGER CHECK (time_resolution_ms > 0),                           -- [P]
  sample_count      INTEGER NOT NULL CHECK (sample_count >= 0),                        -- [P]
  lap_count         INTEGER NOT NULL CHECK (lap_count >= 0),                           -- [P]
  parser_version    TEXT NOT NULL,                                                     -- [P]
  fit_profile       TEXT                                                               -- [P]
) STRICT;

CREATE TABLE core_activity_laps (
  observation_id    INTEGER NOT NULL REFERENCES core_activities ON DELETE CASCADE, -- [P]
  lap_sequence      INTEGER NOT NULL CHECK (lap_sequence >= 1),                    -- [P]
  start_offset_ms   INTEGER,                                                       -- [P]
  end_offset_ms     INTEGER,                                                       -- [P]
  duration_s        REAL CHECK (duration_s >= 0),                                  -- [P]
  distance_m        REAL CHECK (distance_m >= 0),                                  -- [P]
  avg_hr_bpm        REAL CHECK (avg_hr_bpm > 0),                                   -- [P]
  avg_power_w       REAL CHECK (avg_power_w >= 0),                                 -- [P]
  avg_cadence_spm   REAL CHECK (avg_cadence_spm >= 0),                             -- [P]
  elevation_gain_m  REAL CHECK (elevation_gain_m >= 0),                            -- [P]
  lap_trigger       TEXT,                                                          -- [P] if the file has one
  PRIMARY KEY (observation_id, lap_sequence)
) STRICT, WITHOUT ROWID;
```

`core_activity_recordings` is an addition to the specified inventory. Samples store milliseconds from a
time base, which keeps the exact recorded time in a small integer. The base, the clock's resolution and
the parser belong to the recording and not to each sample or to the activity.

Which lap a sample belongs to is derived from times, not stored. Split summaries from the activity
list and detail are never written to `core_activity_laps`.

## Canonical: health

```sql
CREATE TABLE core_daily_health (
  observation_id        INTEGER PRIMARY KEY,                                                -- [R]
  domain                TEXT NOT NULL DEFAULT 'daily_health' CHECK (domain = 'daily_health'), -- [R]
  local_date            TEXT NOT NULL CHECK (local_date IS date(local_date)),               -- [R]
  covered_from_utc      TEXT CHECK (covered_from_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', covered_from_utc)), -- [P]
  covered_to_utc        TEXT CHECK (covered_to_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', covered_to_utc)),     -- [P]
  utc_offset_start_s    INTEGER CHECK (utc_offset_start_s BETWEEN -86400 AND 86400),        -- [P]
  utc_offset_end_s      INTEGER CHECK (utc_offset_end_s BETWEEN -86400 AND 86400),          -- [P]
  includes_wellness     INTEGER CHECK (includes_wellness IN (0, 1)),                        -- [O]
  includes_activity     INTEGER CHECK (includes_activity IN (0, 1)),                        -- [O]
  steps                 INTEGER CHECK (steps >= 0),                                         -- [O]
  step_distance_m       REAL CHECK (step_distance_m >= 0),                                  -- [O]
  floors_ascended       REAL CHECK (floors_ascended >= 0),                                  -- [O]
  floors_descended      REAL CHECK (floors_descended >= 0),                                 -- [O]
  resting_hr_bpm        REAL CHECK (resting_hr_bpm > 0),                                    -- [O] can be the day's minimum
  min_hr_bpm            REAL CHECK (min_hr_bpm > 0),                                        -- [O] lowest 2-minute average
  max_hr_bpm            REAL CHECK (max_hr_bpm > 0),                                        -- [O] highest 2-minute average
  moderate_intensity_min REAL CHECK (moderate_intensity_min >= 0),                          -- [O] Garmin's minutes
  vigorous_intensity_min REAL CHECK (vigorous_intensity_min >= 0),                          -- [O] Garmin's minutes
  stress_avg            REAL CHECK (stress_avg >= 0),                                       -- [O] Garmin's scale
  stress_max            REAL CHECK (stress_max >= 0),                                       -- [O] Garmin's scale
  body_battery_min      REAL CHECK (body_battery_min >= 0),                                 -- [O] Garmin's scale
  body_battery_max      REAL CHECK (body_battery_max >= 0),                                 -- [O] Garmin's scale
  body_battery_charged  REAL CHECK (body_battery_charged >= 0),                             -- [O] Garmin's scale
  body_battery_drained  REAL CHECK (body_battery_drained >= 0),                             -- [O] Garmin's scale
  -- active_energy_kcal, resting_energy_kcal, total_energy_kcal: [U] Garmin says "calories", not kcal
  -- respiration (average, lowest, highest): [U] no unit stated
  -- weekly_intensity_goal_min: [D] a weekly goal inside a daily record, never a daily target
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE
) STRICT;
CREATE INDEX core_daily_health_date ON core_daily_health (local_date);

CREATE TABLE core_sleep_sessions (
  observation_id    INTEGER PRIMARY KEY,                                          -- [P]
  domain            TEXT NOT NULL DEFAULT 'sleep' CHECK (domain = 'sleep'),       -- [P]
  sleep_date        TEXT NOT NULL CHECK (sleep_date IS date(sleep_date)),         -- [P] the date Garmin assigns
  sleep_s           REAL CHECK (sleep_s >= 0),                                    -- [P] without naps
  deep_s            REAL CHECK (deep_s >= 0),                                     -- [P]
  light_s           REAL CHECK (light_s >= 0),                                    -- [P]
  rem_s             REAL CHECK (rem_s >= 0),                                      -- [P]
  awake_s           REAL CHECK (awake_s >= 0),                                    -- [P]
  unmeasurable_s    REAL CHECK (unmeasurable_s >= 0),                             -- [P]
  nap_total_s       REAL CHECK (nap_total_s >= 0),                                -- [P]
  rem_capable       INTEGER CHECK (rem_capable IN (0, 1)),                        -- [P]
  window_basis      TEXT,                                                         -- [P] Garmin's confirmation type
  provider_score    REAL,                                                         -- [P] Garmin's scale
  -- start_utc, end_utc, start_local, end_local: [U] typed as date-time, described as milliseconds
  -- individual naps: [D] until a real record shows them
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE
) STRICT;
CREATE INDEX core_sleep_date ON core_sleep_sessions (sleep_date);

CREATE TABLE core_hrv_daily (
  observation_id   INTEGER PRIMARY KEY,                                             -- [P]
  domain           TEXT NOT NULL DEFAULT 'hrv_daily' CHECK (domain = 'hrv_daily'),  -- [P]
  reporting_date   TEXT NOT NULL CHECK (reporting_date IS date(reporting_date)),    -- [P]
  provider_status  TEXT,                                                            -- [P]
  -- nightly_avg_ms, nightly_5min_high_ms: [U] Garmin states no unit
  -- weekly_avg_ms: [U] a 7-day average, not an observation of this night
  -- baseline_low_upper_ms, baseline_balanced_low_ms, baseline_balanced_upper_ms: [U]
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE
) STRICT;
CREATE INDEX core_hrv_date ON core_hrv_daily (reporting_date);

CREATE TABLE core_body_measurements (
  observation_id    INTEGER PRIMARY KEY,                                                          -- [P]
  domain            TEXT NOT NULL DEFAULT 'body_measurement' CHECK (domain = 'body_measurement'), -- [P]
  measured_at_utc   TEXT CHECK (measured_at_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', measured_at_utc)), -- [P]
  local_date        TEXT NOT NULL CHECK (local_date IS date(local_date)),                         -- [P]
  time_precision    TEXT NOT NULL CHECK (time_precision IN ('second', 'minute', 'date')),         -- [P]
  time_zone         TEXT,                                                                         -- [P]
  body_mass_kg      REAL CHECK (body_mass_kg > 0),                                                -- [P]
  waist_m           REAL CHECK (waist_m > 0),                                                     -- [P] manual
  method            TEXT,                                                                         -- [P] scale, typed, unknown
  notes             TEXT,                                                                         -- [P] private
  -- body_fat_pct, body_water_pct, muscle_mass_kg, bone_mass_kg: [U] Garmin states no unit
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE,
  CHECK (time_precision = 'date' OR measured_at_utc IS NOT NULL)
) STRICT;
CREATE INDEX core_body_date ON core_body_measurements (local_date, measured_at_utc);
```

## Canonical: strength (M4)

```sql
CREATE TABLE core_exercise_library (
  exercise_id        INTEGER PRIMARY KEY,                         -- [P]
  name               TEXT NOT NULL UNIQUE COLLATE NOCASE,         -- [P] can be renamed, the key stays
  category           TEXT,                                        -- [P]
  equipment          TEXT,                                        -- [P]
  primary_muscle     TEXT,                                        -- [P]
  secondary_muscles  TEXT CHECK (json_valid(secondary_muscles)),  -- [P] a list of fixed terms
  modality           TEXT NOT NULL CHECK (modality IN
    ('external_load', 'bodyweight', 'bodyweight_plus_load', 'assisted', 'timed')), -- [P]
  is_archived        INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0, 1))      -- [P]
) STRICT;

CREATE TABLE core_strength_sessions (
  observation_id  INTEGER PRIMARY KEY,                                                          -- [P]
  domain          TEXT NOT NULL DEFAULT 'strength_session' CHECK (domain = 'strength_session'), -- [P]
  local_date      TEXT NOT NULL CHECK (local_date IS date(local_date)),                         -- [P]
  start_utc       TEXT CHECK (start_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', start_utc)),          -- [P]
  end_utc         TEXT CHECK (end_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', end_utc)),              -- [P]
  time_zone       TEXT,                                                                         -- [P]
  duration_s      REAL CHECK (duration_s >= 0),                                                 -- [P]
  notes           TEXT,                                                                         -- [P] private
  -- The same workout as recorded by a watch. Totals count it once.
  recorded_activity_id INTEGER UNIQUE REFERENCES core_activities ON DELETE SET NULL,            -- [P]
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE
) STRICT;
CREATE INDEX core_strength_date ON core_strength_sessions (local_date);

CREATE TABLE core_strength_exercises (
  strength_exercise_id  INTEGER PRIMARY KEY,                                                    -- [P]
  observation_id        INTEGER NOT NULL REFERENCES core_strength_sessions ON DELETE CASCADE,   -- [P]
  exercise_sequence     INTEGER NOT NULL CHECK (exercise_sequence >= 1),                        -- [P]
  exercise_id           INTEGER NOT NULL REFERENCES core_exercise_library,                      -- [P]
  notes                 TEXT,                                                                   -- [P] private
  UNIQUE (observation_id, exercise_sequence)
) STRICT;
CREATE INDEX core_strength_exercise_history ON core_strength_exercises (exercise_id);

CREATE TABLE core_strength_sets (
  strength_exercise_id  INTEGER NOT NULL REFERENCES core_strength_exercises ON DELETE CASCADE,  -- [P]
  set_sequence          INTEGER NOT NULL CHECK (set_sequence >= 1),                             -- [P]
  load_kg               REAL CHECK (load_kg >= 0),                                              -- [P]
  load_basis            TEXT CHECK (load_basis IN ('external', 'added', 'assistance')),         -- [P]
  repetitions           INTEGER CHECK (repetitions >= 0),                                       -- [P]
  duration_s            REAL CHECK (duration_s >= 0),                                           -- [P]
  rpe                   REAL CHECK (rpe BETWEEN 0 AND 10),                                      -- [P]
  rir                   REAL CHECK (rir >= 0),                                                  -- [P]
  set_kind              TEXT,                                                                   -- [P] warm-up, working
  is_completed          INTEGER CHECK (is_completed IN (0, 1)),                                 -- [P]
  rest_s                REAL CHECK (rest_s >= 0),                                               -- [P]
  notes                 TEXT,                                                                   -- [P] private
  PRIMARY KEY (strength_exercise_id, set_sequence),
  CHECK ((load_kg IS NULL) = (load_basis IS NULL))
) STRICT, WITHOUT ROWID;
```

An assisted pull-up is a load with the basis `assistance`, not a negative load. A plain bodyweight set has
no load. The approved structure has four tables. If muscle groups need queries of their own, M4 can replace
the list with a fifth.

## Canonical: nutrition (M4)

```sql
CREATE TABLE core_food_library (
  food_id         INTEGER PRIMARY KEY,                                                  -- [P]
  name            TEXT NOT NULL,                                                        -- [P]
  brand           TEXT,                                                                 -- [P]
  basis_amount    REAL NOT NULL CHECK (basis_amount > 0),                               -- [P]
  basis_unit      TEXT NOT NULL CHECK (basis_unit IN ('g', 'ml', 'serving')),           -- [P]
  energy_kcal     REAL CHECK (energy_kcal >= 0),                                        -- [P] as labeled
  protein_g       REAL CHECK (protein_g >= 0),                                          -- [P]
  carbohydrate_g  REAL CHECK (carbohydrate_g >= 0),                                     -- [P]
  fat_g           REAL CHECK (fat_g >= 0),                                              -- [P]
  fiber_g         REAL CHECK (fiber_g >= 0),                                            -- [P]
  label_source    TEXT,                                                                 -- [P]
  is_archived     INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0, 1))              -- [P]
  -- micronutrients: [D] no requirement yet
) STRICT;

CREATE TABLE core_nutrition_entries (
  observation_id   INTEGER PRIMARY KEY,                                                        -- [P]
  domain           TEXT NOT NULL DEFAULT 'nutrition_entry' CHECK (domain = 'nutrition_entry'), -- [P]
  food_id          INTEGER REFERENCES core_food_library ON DELETE SET NULL,                    -- [P] a link only
  local_date       TEXT NOT NULL CHECK (local_date IS date(local_date)),                       -- [P]
  consumed_at_utc  TEXT CHECK (consumed_at_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', consumed_at_utc)), -- [P]
  time_zone        TEXT,                                                                       -- [P]
  meal             TEXT,                                                                       -- [P]
  quantity         REAL NOT NULL CHECK (quantity > 0),                                         -- [P] in basis_unit
  -- Copied from the food when logged. Editing the food never changes these.
  food_name        TEXT NOT NULL,                                                              -- [P]
  basis_amount     REAL NOT NULL CHECK (basis_amount > 0),                                     -- [P]
  basis_unit       TEXT NOT NULL CHECK (basis_unit IN ('g', 'ml', 'serving')),                 -- [P]
  energy_kcal      REAL CHECK (energy_kcal >= 0),                                              -- [P] per basis
  protein_g        REAL CHECK (protein_g >= 0),                                                -- [P] per basis
  carbohydrate_g   REAL CHECK (carbohydrate_g >= 0),                                           -- [P] per basis
  fat_g            REAL CHECK (fat_g >= 0),                                                    -- [P] per basis
  fiber_g          REAL CHECK (fiber_g >= 0),                                                  -- [P] per basis
  notes            TEXT,                                                                       -- [P] private
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE
) STRICT;
CREATE INDEX core_nutrition_date ON core_nutrition_entries (local_date);
CREATE INDEX core_nutrition_food ON core_nutrition_entries (food_id);
```

What was eaten is `quantity / basis_amount` times each value, calculated when read. Correcting an entry
makes a new version of it. Correcting a food affects later entries only, unless the owner chooses to
correct past ones, which makes a new version of each. Energy is the labeled value and is never computed
from macronutrients in its place.

## Canonical: planning (M6)

```sql
CREATE TABLE core_training_plans (
  training_plan_id  INTEGER PRIMARY KEY,                               -- [P]
  name              TEXT NOT NULL,                                     -- [P]
  starts_on         TEXT CHECK (starts_on IS date(starts_on)),         -- [P]
  ends_on           TEXT CHECK (ends_on IS date(ends_on)),             -- [P]
  is_archived       INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0, 1)) -- [P]
) STRICT;

CREATE TABLE core_planned_workouts (
  planned_workout_id  INTEGER PRIMARY KEY,                                        -- [P]
  training_plan_id    INTEGER REFERENCES core_training_plans,                     -- [P]
  local_date          TEXT NOT NULL CHECK (local_date IS date(local_date)),       -- [P]
  start_local         TEXT CHECK (start_local IS strftime('%Y-%m-%dT%H:%M:%S', start_local)), -- [P]
  time_zone           TEXT,                                                       -- [P]
  workout_type        TEXT NOT NULL,                                              -- [P]
  title               TEXT,                                                       -- [P] private
  target_distance_m   REAL CHECK (target_distance_m >= 0),                        -- [P]
  target_duration_s   REAL CHECK (target_duration_s >= 0),                        -- [P]
  calendar_event_id   TEXT                                                        -- [P] depends on M6
) STRICT;
CREATE INDEX core_planned_date ON core_planned_workouts (local_date);
CREATE INDEX core_planned_plan ON core_planned_workouts (training_plan_id);

-- Many to many, always explicit. No row means "not linked", not "missed".
CREATE TABLE core_workout_links (
  planned_workout_id  INTEGER NOT NULL REFERENCES core_planned_workouts ON DELETE CASCADE, -- [P]
  observation_id      INTEGER NOT NULL,                                                    -- [P]
  domain              TEXT NOT NULL CHECK (domain IN ('activity', 'strength_session')),    -- [P]
  linked_by           TEXT NOT NULL CHECK (linked_by IN ('owner', 'rule')),                -- [P]
  linked_at           TEXT NOT NULL CHECK (linked_at IS strftime('%Y-%m-%dT%H:%M:%SZ', linked_at)), -- [P]
  PRIMARY KEY (planned_workout_id, observation_id),
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE
) STRICT, WITHOUT ROWID;
CREATE INDEX core_links_observation ON core_workout_links (observation_id);
```

Plans are intentions, not observations, so they have no entry in `core_observations`. Whether edits to a
plan need history is an M6 question.

## Analytical layer (M5)

```sql
CREATE TABLE analytics_model_versions (
  model_version_id  INTEGER PRIMARY KEY,   -- [P]
  model_key         TEXT NOT NULL,         -- [P]
  version           TEXT NOT NULL,         -- [P] changes with the algorithm
  description       TEXT NOT NULL,         -- [P]
  UNIQUE (model_key, version)
) STRICT;

CREATE TABLE analytics_runs (
  run_id               INTEGER PRIMARY KEY,                                               -- [P]
  model_version_id     INTEGER NOT NULL REFERENCES analytics_model_versions,              -- [P]
  status               TEXT NOT NULL CHECK (status IN ('succeeded', 'failed')),           -- [P]
  validity             TEXT NOT NULL CHECK (validity IN
    ('current', 'stale', 'historical', 'invalidated')),                                   -- [P]
  calculated_at        TEXT NOT NULL CHECK (calculated_at IS strftime('%Y-%m-%dT%H:%M:%SZ', calculated_at)), -- [P]
  selection            TEXT NOT NULL CHECK (json_valid(selection)),                       -- [P] domains, dates, filters
  parameters           TEXT NOT NULL CHECK (json_valid(parameters)),                      -- [P]
  random_seed          INTEGER,                                                           -- [P]
  random_kind          TEXT,                                                              -- [P] R's RNGkind()
  pipeline_version_id  INTEGER NOT NULL REFERENCES meta_pipeline_versions,                -- [P]
  code_commit          TEXT NOT NULL,                                                     -- [P]
  environment          TEXT NOT NULL CHECK (json_valid(environment)),                     -- [P] R, packages, platform, BLAS
  inputs_sha256        TEXT NOT NULL CHECK (length(inputs_sha256) = 64)                   -- [P]
) STRICT;
CREATE INDEX analytics_runs_model ON analytics_runs (model_version_id, calculated_at);
CREATE INDEX analytics_runs_validity ON analytics_runs (validity);

CREATE TABLE analytics_run_inputs (
  run_id                  INTEGER NOT NULL REFERENCES analytics_runs ON DELETE CASCADE,            -- [P]
  observation_version_id  INTEGER NOT NULL REFERENCES core_observation_versions ON DELETE CASCADE, -- [P]
  PRIMARY KEY (run_id, observation_version_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX analytics_inputs_version ON analytics_run_inputs (observation_version_id);

CREATE TABLE analytics_results (
  run_id       INTEGER NOT NULL REFERENCES analytics_runs ON DELETE CASCADE, -- [P]
  result_key   TEXT NOT NULL,                                                -- [P] defined by the model
  result       TEXT NOT NULL CHECK (json_valid(result)),                     -- [P]
  PRIMARY KEY (run_id, result_key)
) STRICT, WITHOUT ROWID;
```

`analytics_results` is only a place for small summaries. Forecasts and other series get tables of their own
in M5.

## Table properties

Milestone is the one that may create the table. Cardinality and growth are **estimates for planning**, not
measurements. Every table holds private data and is never logged or exported without a request.

| Table | Unit of observation | Milestone | Privacy | When something changes | Deleted by |
|---|---|---|---|---|---|
| `meta_sources` | One local source | M2.2 | Low | Never | Not deleted |
| `meta_pipeline_versions` | One set of rules | M2.2 | None | New row | Not deleted |
| `meta_metrics` | One metric | M2.3 | None | Retired, not removed | Not deleted |
| `meta_ingestion_batches` | One bounded read | M2.2 | Dates | State moves forward | Kept as provenance |
| `meta_sync_checkpoints` | One kind of data | M2.5 | Dates | Updated with committed data | With its source |
| `meta_deletions` | One request | M2.2 | Low | `completed_at` only | Owner |
| `meta_deletion_suppressions` | One deleted item | M2.2 | Identifier or date | Never | Owner |
| `raw_records` | One source record and operation | M2.2 | Identifier | Pointer moves | Deletion procedure |
| `raw_record_revisions` | One occurrence of changed content | M2.2 | **Health data and private text** | Never. Redaction adds a replacement | With its record |
| `raw_retrievals` | One sighting | M2.2 | Low | Never | With its revision |
| `raw_validations`, `raw_validation_issues` | One check, one problem | M2.2 | Field names | New rules, new row | With its revision |
| `raw_sample_blocks` | One decoded file part | M2.4 | **Health data** | Never | With its revision |
| `core_observations` | One real-world event or day | M2.3 | Identifier | Pointer moves | Deletion procedure |
| `core_observation_versions` | One interpretation | M2.3 | **Health data and private text** | New row | With its observation |
| `core_observation_lineage` | One version and one source revision | M2.3 | Low | Never | With its version |
| `core_measurement_status` | One missing or excluded value | M2.3 | Field names | Replaced with the version | With its observation |
| `core_activities`, `core_running_activities` | One activity | M2.3 | **Health data, name, description** | Replaced, old one in versions | With its observation |
| `core_activity_recordings` | One decoded recording | M2.4 | Low | Replaced | With its activity |
| `core_activity_samples` | One recorded sample | M2.4 | **Health data** | Replaced as a set | With its activity |
| `core_activity_laps` | One recorded lap | M2.4 | **Health data** | Replaced as a set | With its activity |
| `core_daily_health` | One local date and source | M2.3 | **Health data** | Replaced, old one in versions | With its observation |
| `core_sleep_sessions` | One main sleep period per reporting date | M2.3 | **Health data** | Same | With its observation |
| `core_hrv_daily` | One reporting date | M2.3 | **Health data** | Same | With its observation |
| `core_body_measurements` | One measurement event | M2.3, manual in M4 | **Health data** | Same | With its observation |
| `core_exercise_library`, `core_food_library` | One definition | M4 | Low | Updated | Archived, or deleted if unused |
| `core_strength_*` | Session, exercise in it, set | M4 | **Health data, notes** | New version of the session | With its session |
| `core_nutrition_entries` | One food eaten once | M4 | **Health data, notes** | New version | With its observation |
| `core_training_plans`, `core_planned_workouts`, `core_workout_links` | Plan, intention, link | M6 | Titles | M6 decides | Owner |
| `analytics_*` | Model version, run, input, result | M5 | **Derived health data** | Run becomes stale | Owner, or when an input is deleted |

| Table | Rows in 10 years (estimate) | Main queries | Checked by code, beyond the constraints | Open |
|---|---|---|---|---|
| `meta_ingestion_batches` | 440,000 at five kinds each hour | Running, latest per kind | Allowed state changes | M2.5 sets the real frequency |
| `raw_records` | 20,000 | By identity | Identity agrees with the payload | Stability of Garmin's identifiers |
| `raw_record_revisions` | 50,000, 200 MB at 4 KB each | Current, history | Hash matches the payload | How often Garmin revises |
| `raw_retrievals` | 2 to 5 million if every hourly read overlaps a week | Last seen, batch content | | M2.5: fewer or smaller overlaps |
| `raw_validations` | 50,000 per rule set | Quarantine review | Codes and paths come from fixed lists | |
| `raw_sample_blocks` | 8,000 | One recording | Hash and row count | [Whether to keep them](open-decisions.md#od-07) |
| `core_observations`, versions, lineage | 20,000, 60,000, 100,000 | Current by identity, by source revision | At least one lineage row, or a manual source | |
| `core_measurement_status` | 50,000 | Coverage by metric | Status given exactly when the value is `NULL` for that reason | |
| `core_activities` | 4,000 | Dates, type and dates, one | Local time agrees with UTC and offset | List and detail equality |
| `core_activity_samples` | **20,000,000** (approved test size) | One activity in order | Sequence has no gaps | Everything, until M2.4 |
| `core_activity_laps` | 40,000 | One activity in order | | Same |
| `core_daily_health` | 3,650 | Range of dates | Identity equals the date | Energy and respiration units |
| `core_sleep_sessions`, `core_hrv_daily` | 3,650 each | Range of dates | Stages are not forced to add up | No real record seen |
| `core_body_measurements` | 5,000 | Range of dates | Conflicting events flagged | No real record seen |
| `core_strength_sets` | 50,000 | Exercise history, one session | Modality agrees with the values | M4 workflow |
| `core_nutrition_entries` | 50,000 | Day, range of days | | M4 workflow |
| `analytics_run_inputs` | Runs times observations used | Inputs of a run, runs using a version | Hash matches the list | M5 |

Reads for one activity's samples return thousands of rows, never the whole table.

## Indexes

Primary keys and `UNIQUE` constraints already have an index, so these cases need no other: identity lookup,
revisions in order, retrievals of a revision, samples and laps in order, and sets in order. Every
other index above supports a named query:

| Index | Supports |
|---|---|
| `meta_batches_one_running` | Rule: one running batch per kind |
| `meta_batches_history` | Latest batches of a kind |
| `raw_records_entity` | All operations of one entity, for matching and deletion |
| `raw_retrievals_batch` | Content of a batch |
| `raw_validations_problems` | Quarantine review. Small, because valid rows are left out |
| `core_lineage_revision`, `core_status_revision` | What depends on a source revision, and safe deletion |
| `core_status_metric` | Missing-value coverage |
| `core_activities_date`, `core_activities_type_date` | History, recent runs |
| Other `*_date` indexes | Ranges of dates |
| `core_strength_exercise_history` | One exercise over time |
| `core_nutrition_food`, `core_planned_plan`, `core_links_observation` | Foreign key checks and joins |
| `analytics_runs_model`, `analytics_runs_validity`, `analytics_inputs_version` | Results of a model, stale runs, finding runs to mark stale |

Foreign keys to `meta_pipeline_versions`, and those from checkpoints and suppressions to their parents,
have no index on purpose. Those parents are practically never deleted.

`raw_validations_problems` is used only when the query says `outcome <> 'valid'`. With
`outcome = 'quarantined'` SQLite reads the whole table, so the query must include both conditions.

Ordering matters: a range on `local_date` can also sort by it. For equal dates, activities are sorted
by `start_local` after the range has made the list short. M2.6 must confirm each with
`EXPLAIN QUERY PLAN`, see [acceptance](acceptance.md#performance).
