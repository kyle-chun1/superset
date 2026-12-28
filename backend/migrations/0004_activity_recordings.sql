-- Samples and laps from original activity files (M2.4).
-- The design is in docs/database/fit-recordings.md. The file itself is never stored.

-- The approved fields of one file as the device encoded them, compressed. Written once.
CREATE TABLE raw_sample_blocks (
  raw_revision_id     INTEGER NOT NULL REFERENCES raw_record_revisions ON DELETE CASCADE,
  block_kind          TEXT NOT NULL CHECK (block_kind IN ('samples', 'laps', 'timer_events')),
  row_count           INTEGER NOT NULL CHECK (row_count >= 0),
  encoding            TEXT NOT NULL,  -- format of the text and compression
  uncompressed_bytes  INTEGER NOT NULL CHECK (uncompressed_bytes > 0),
  content_sha256      TEXT NOT NULL CHECK (length(content_sha256) = 64),  -- before compression
  content             BLOB NOT NULL,
  PRIMARY KEY (raw_revision_id, block_kind)
) STRICT;
--> statement
-- The current recording of an activity: which blocks and rules its samples and laps came from.
CREATE TABLE core_activity_recordings (
  observation_id       INTEGER PRIMARY KEY REFERENCES core_activities ON DELETE CASCADE,
  raw_revision_id      INTEGER NOT NULL REFERENCES raw_record_revisions,
  pipeline_version_id  INTEGER NOT NULL REFERENCES meta_pipeline_versions,
  time_base_utc        TEXT CHECK (time_base_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', time_base_utc)),  -- not the activity's start
  time_resolution_ms   INTEGER CHECK (time_resolution_ms > 0),
  sample_count         INTEGER NOT NULL CHECK (sample_count >= 0),
  lap_count            INTEGER NOT NULL CHECK (lap_count >= 0),
  parser_version       TEXT NOT NULL,
  fit_profile          TEXT NOT NULL  -- as stated in the file
) STRICT;
--> statement
-- For safe deletion of a source revision.
CREATE INDEX core_recordings_revision ON core_activity_recordings (raw_revision_id);
--> statement
CREATE TABLE core_activity_samples (
  observation_id   INTEGER NOT NULL REFERENCES core_activity_recordings ON DELETE CASCADE,
  sample_sequence  INTEGER NOT NULL CHECK (sample_sequence >= 1),  -- order in the file
  offset_ms        INTEGER,  -- from the time base. Can repeat or go back
  hr_bpm           REAL CHECK (hr_bpm > 0),
  speed_mps        REAL CHECK (speed_mps >= 0),
  cadence_rpm      REAL CHECK (cadence_rpm >= 0),  -- as in the file, not steps
  power_w          REAL CHECK (power_w >= 0),
  distance_m       REAL CHECK (distance_m >= 0),  -- cumulative
  elevation_m      REAL,
  PRIMARY KEY (observation_id, sample_sequence)
) STRICT, WITHOUT ROWID;
--> statement
CREATE TABLE core_activity_laps (
  observation_id    INTEGER NOT NULL REFERENCES core_activity_recordings ON DELETE CASCADE,
  lap_sequence      INTEGER NOT NULL CHECK (lap_sequence >= 1),
  start_offset_ms   INTEGER,  -- the end is this plus elapsed_s
  elapsed_s         REAL CHECK (elapsed_s >= 0),  -- with pauses
  timer_s           REAL CHECK (timer_s >= 0),  -- without pauses
  distance_m        REAL CHECK (distance_m >= 0),
  avg_hr_bpm        REAL CHECK (avg_hr_bpm > 0),
  avg_speed_mps     REAL CHECK (avg_speed_mps >= 0),
  avg_cadence_rpm   REAL CHECK (avg_cadence_rpm >= 0),
  avg_power_w       REAL CHECK (avg_power_w >= 0),
  elevation_gain_m  REAL CHECK (elevation_gain_m >= 0),
  elevation_loss_m  REAL CHECK (elevation_loss_m >= 0),
  lap_trigger       TEXT,
  PRIMARY KEY (observation_id, lap_sequence)
) STRICT, WITHOUT ROWID;
