-- Canonical observations and measurement metadata (M2.3).
-- The design is in docs/database/schema.md. Left out until a source or a unit exists:
-- core_hrv_daily, the provider's sleep score, and the manual columns of body measurements.
-- An activity's local start may be empty: two forms of it can disagree (OD-06).

-- Loaded from the measurement dictionary. Lets other tables name a metric with a foreign key.
CREATE TABLE meta_metrics (
  metric_key  TEXT PRIMARY KEY,
  domain      TEXT NOT NULL,
  since       TEXT NOT NULL,  -- first dictionary version with it
  retired_in  TEXT,
  UNIQUE (metric_key, domain)
) STRICT, WITHOUT ROWID;
--> statement
CREATE TABLE core_observations (
  observation_id      INTEGER PRIMARY KEY,
  domain              TEXT NOT NULL CHECK (domain IN
    ('activity', 'daily_health', 'sleep', 'hrv_daily', 'body_measurement',
     'strength_session', 'nutrition_entry')),
  source_id           INTEGER NOT NULL REFERENCES meta_sources,
  identity_key        TEXT NOT NULL CHECK (
    identity_key GLOB 'id:?*' OR identity_key GLOB 'date:?*'
    OR identity_key GLOB 'time:?*' OR identity_key GLOB 'new:?*'),  -- never 'unresolved:'
  current_version_id  INTEGER,  -- empty only inside a transaction
  UNIQUE (source_id, domain, identity_key),
  UNIQUE (observation_id, domain),
  FOREIGN KEY (observation_id, current_version_id)
    REFERENCES core_observation_versions (observation_id, observation_version_id)
) STRICT;
--> statement
-- Every interpretation an observation has had. Never updated.
CREATE TABLE core_observation_versions (
  observation_version_id  INTEGER PRIMARY KEY,
  observation_id          INTEGER NOT NULL REFERENCES core_observations ON DELETE CASCADE,
  version_number          INTEGER NOT NULL CHECK (version_number >= 1),
  cause                   TEXT NOT NULL CHECK (cause IN
    ('initial', 'source_revision', 'rules_changed', 'identity_resolved', 'owner_edit', 'redaction')),
  pipeline_version_id     INTEGER NOT NULL REFERENCES meta_pipeline_versions,
  created_at              TEXT NOT NULL CHECK (created_at IS strftime('%Y-%m-%dT%H:%M:%SZ', created_at)),
  snapshot_sha256         TEXT NOT NULL CHECK (length(snapshot_sha256) = 64),
  snapshot                TEXT NOT NULL CHECK (json_valid(snapshot)),  -- values and statuses
  UNIQUE (observation_id, version_number),
  UNIQUE (observation_id, observation_version_id)
) STRICT;
--> statement
CREATE TABLE core_observation_lineage (
  observation_version_id  INTEGER NOT NULL REFERENCES core_observation_versions ON DELETE CASCADE,
  raw_revision_id         INTEGER NOT NULL REFERENCES raw_record_revisions,
  PRIMARY KEY (observation_version_id, raw_revision_id)
) STRICT, WITHOUT ROWID;
--> statement
CREATE INDEX core_lineage_revision ON core_observation_lineage (raw_revision_id);
--> statement
-- Why a value is NULL in the current version. No row for ordinary values.
CREATE TABLE core_measurement_status (
  observation_id   INTEGER NOT NULL,
  metric_key       TEXT NOT NULL,
  domain           TEXT NOT NULL,
  status           TEXT NOT NULL CHECK (status IN
    ('absent', 'source_null', 'invalid', 'unresolved', 'not_applicable', 'unknown')),
  reason_code      TEXT NOT NULL,  -- a fixed code, such as 'source_disagreement'
  raw_revision_id  INTEGER REFERENCES raw_record_revisions,
  PRIMARY KEY (observation_id, metric_key),
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE,
  FOREIGN KEY (metric_key, domain) REFERENCES meta_metrics (metric_key, domain)
) STRICT, WITHOUT ROWID;
--> statement
CREATE INDEX core_status_metric ON core_measurement_status (metric_key, status);
--> statement
CREATE INDEX core_status_revision ON core_measurement_status (raw_revision_id);
--> statement
CREATE TABLE core_activities (
  observation_id     INTEGER PRIMARY KEY,
  domain             TEXT NOT NULL DEFAULT 'activity' CHECK (domain = 'activity'),
  external_id        TEXT,
  activity_type      TEXT NOT NULL,  -- 'unknown' if unmapped
  source_type_key    TEXT,
  name               TEXT,  -- private
  description        TEXT,  -- private
  start_utc          TEXT CHECK (start_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', start_utc)),
  end_utc            TEXT CHECK (end_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', end_utc)),
  start_local        TEXT CHECK (start_local IS strftime('%Y-%m-%dT%H:%M:%S', start_local)),
  local_date         TEXT CHECK (local_date IS substr(start_local, 1, 10)),
  time_zone          TEXT,  -- IANA name
  utc_offset_s       INTEGER CHECK (utc_offset_s BETWEEN -86400 AND 86400),
  zone_basis         TEXT NOT NULL CHECK (zone_basis IN
    ('source_zone', 'offset_only', 'none', 'conflict')),
  duration_s         REAL CHECK (duration_s >= 0),
  moving_duration_s  REAL CHECK (moving_duration_s >= 0),
  elapsed_duration_s REAL CHECK (elapsed_duration_s >= 0),
  distance_m         REAL CHECK (distance_m >= 0),
  elevation_gain_m   REAL CHECK (elevation_gain_m >= 0),
  elevation_loss_m   REAL CHECK (elevation_loss_m >= 0),
  avg_elevation_m    REAL,
  min_elevation_m    REAL,
  max_elevation_m    REAL,
  avg_speed_mps      REAL CHECK (avg_speed_mps >= 0),  -- Garmin's average
  max_speed_mps      REAL CHECK (max_speed_mps >= 0),
  avg_hr_bpm         REAL CHECK (avg_hr_bpm > 0),
  min_hr_bpm         REAL CHECK (min_hr_bpm > 0),
  max_hr_bpm         REAL CHECK (max_hr_bpm > 0),
  energy_kcal        REAL CHECK (energy_kcal >= 0),  -- estimate
  basal_energy_kcal  REAL CHECK (basal_energy_kcal >= 0),  -- estimate
  lap_count          INTEGER CHECK (lap_count >= 0),
  is_manual          INTEGER CHECK (is_manual IN (0, 1)),
  is_trimmed         INTEGER CHECK (is_trimmed IN (0, 1)),
  elevation_corrected INTEGER CHECK (elevation_corrected IN (0, 1)),
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE
) STRICT;
--> statement
CREATE INDEX core_activities_date ON core_activities (local_date);
--> statement
CREATE INDEX core_activities_type_date ON core_activities (activity_type, local_date);
--> statement
CREATE TABLE core_running_activities (
  observation_id            INTEGER PRIMARY KEY REFERENCES core_activities ON DELETE CASCADE,
  avg_cadence_spm           REAL CHECK (avg_cadence_spm >= 0),  -- steps/min, both feet
  max_cadence_spm           REAL CHECK (max_cadence_spm >= 0),
  avg_stride_length_m       REAL CHECK (avg_stride_length_m >= 0),  -- from cm
  avg_ground_contact_s      REAL CHECK (avg_ground_contact_s >= 0),  -- from ms
  avg_vertical_oscillation_m REAL CHECK (avg_vertical_oscillation_m >= 0),  -- from cm
  avg_grade_adjusted_speed_mps REAL CHECK (avg_grade_adjusted_speed_mps >= 0),
  avg_power_w               REAL CHECK (avg_power_w >= 0),  -- method not stated
  max_power_w               REAL CHECK (max_power_w >= 0),
  normalized_power_w        REAL CHECK (normalized_power_w >= 0)
) STRICT;
--> statement
CREATE TABLE core_daily_health (
  observation_id        INTEGER PRIMARY KEY,
  domain                TEXT NOT NULL DEFAULT 'daily_health' CHECK (domain = 'daily_health'),
  local_date            TEXT NOT NULL CHECK (local_date IS date(local_date)),
  covered_from_utc      TEXT CHECK (covered_from_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', covered_from_utc)),
  covered_to_utc        TEXT CHECK (covered_to_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', covered_to_utc)),
  utc_offset_start_s    INTEGER CHECK (utc_offset_start_s BETWEEN -86400 AND 86400),
  utc_offset_end_s      INTEGER CHECK (utc_offset_end_s BETWEEN -86400 AND 86400),
  includes_wellness     INTEGER CHECK (includes_wellness IN (0, 1)),
  includes_activity     INTEGER CHECK (includes_activity IN (0, 1)),
  steps                 INTEGER CHECK (steps >= 0),
  step_distance_m       REAL CHECK (step_distance_m >= 0),
  floors_ascended       REAL CHECK (floors_ascended >= 0),
  floors_descended      REAL CHECK (floors_descended >= 0),
  resting_hr_bpm        REAL CHECK (resting_hr_bpm > 0),  -- can be the day's minimum
  min_hr_bpm            REAL CHECK (min_hr_bpm > 0),  -- lowest 2-minute average
  max_hr_bpm            REAL CHECK (max_hr_bpm > 0),  -- highest 2-minute average
  moderate_intensity_min REAL CHECK (moderate_intensity_min >= 0),  -- Garmin's minutes
  vigorous_intensity_min REAL CHECK (vigorous_intensity_min >= 0),  -- Garmin's minutes
  stress_avg            REAL CHECK (stress_avg >= 0),  -- Garmin's scale
  stress_max            REAL CHECK (stress_max >= 0),  -- Garmin's scale
  body_battery_min      REAL CHECK (body_battery_min >= 0),  -- Garmin's scale
  body_battery_max      REAL CHECK (body_battery_max >= 0),  -- Garmin's scale
  body_battery_charged  REAL CHECK (body_battery_charged >= 0),  -- Garmin's scale
  body_battery_drained  REAL CHECK (body_battery_drained >= 0),  -- Garmin's scale
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE
) STRICT;
--> statement
CREATE INDEX core_daily_health_date ON core_daily_health (local_date);
--> statement
CREATE TABLE core_sleep_sessions (
  observation_id    INTEGER PRIMARY KEY,
  domain            TEXT NOT NULL DEFAULT 'sleep' CHECK (domain = 'sleep'),
  sleep_date        TEXT NOT NULL CHECK (sleep_date IS date(sleep_date)),  -- the date Garmin assigns
  sleep_s           REAL CHECK (sleep_s >= 0),  -- without naps
  deep_s            REAL CHECK (deep_s >= 0),
  light_s           REAL CHECK (light_s >= 0),
  rem_s             REAL CHECK (rem_s >= 0),
  awake_s           REAL CHECK (awake_s >= 0),
  unmeasurable_s    REAL CHECK (unmeasurable_s >= 0),
  nap_total_s       REAL CHECK (nap_total_s >= 0),
  rem_capable       INTEGER CHECK (rem_capable IN (0, 1)),
  window_basis      TEXT,  -- Garmin's confirmation type
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE
) STRICT;
--> statement
CREATE INDEX core_sleep_date ON core_sleep_sessions (sleep_date);
--> statement
CREATE TABLE core_body_measurements (
  observation_id    INTEGER PRIMARY KEY,
  domain            TEXT NOT NULL DEFAULT 'body_measurement' CHECK (domain = 'body_measurement'),
  measured_at_utc   TEXT CHECK (measured_at_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', measured_at_utc)),
  local_date        TEXT NOT NULL CHECK (local_date IS date(local_date)),
  time_precision    TEXT NOT NULL CHECK (time_precision IN ('second', 'minute', 'date')),
  body_mass_kg      REAL CHECK (body_mass_kg > 0),
  FOREIGN KEY (observation_id, domain) REFERENCES core_observations (observation_id, domain) ON DELETE CASCADE,
  CHECK (time_precision = 'date' OR measured_at_utc IS NOT NULL)
) STRICT;
--> statement
CREATE INDEX core_body_date ON core_body_measurements (local_date, measured_at_utc);
