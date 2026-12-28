-- Synchronization (M2.5). The design is in docs/integrations/synchronization.md.
-- The sync_ tables hold operational state only: no measurement and no text from a provider.
-- REAL times are seconds since 1970, because pacing and budgets need fractions of a second.

-- One row: who may synchronize, the last reading of both clocks, and what stops everybody.
CREATE TABLE sync_coordinator (
  id               INTEGER PRIMARY KEY CHECK (id = 1),
  fence            INTEGER NOT NULL CHECK (fence >= 0),  -- one more for each owner, never reused
  held             INTEGER NOT NULL CHECK (held IN (0, 1)),
  expires_at       REAL,
  clock_wall       REAL,
  clock_uptime     REAL,  -- seconds since the computer started
  clock_boot       TEXT,  -- a random text of the system for each start, no identity of the computer
  cooldown_set_at  REAL,
  cooldown_until   REAL,
  cooldown_reason  TEXT,
  halted_reason    TEXT,  -- a fixed code. Only the owner removes it
  CHECK (held = 0 OR expires_at IS NOT NULL),
  CHECK ((clock_wall IS NULL) = (clock_uptime IS NULL)),
  CHECK ((clock_wall IS NULL) = (clock_boot IS NULL)),
  CHECK ((cooldown_until IS NULL) = (cooldown_set_at IS NULL)),
  CHECK ((cooldown_until IS NULL) = (cooldown_reason IS NULL))
) STRICT;
--> statement
INSERT INTO sync_coordinator (id, fence, held) VALUES (1, 0, 0);
--> statement
-- One execution. Kept for 30 days, and the last success until there is a newer one.
CREATE TABLE sync_runs (
  run_id            INTEGER PRIMARY KEY,
  fence             INTEGER NOT NULL UNIQUE,
  mode              TEXT NOT NULL CHECK (mode IN
    ('full', 'incremental', 'backfill', 'reconciliation', 'local')),
  state             TEXT NOT NULL CHECK (state IN
    ('running', 'finished', 'suspended', 'failed', 'cancelled', 'interrupted')),
  stop_reason       TEXT,  -- fixed codes only
  cancel_requested  INTEGER NOT NULL DEFAULT 0 CHECK (cancel_requested IN (0, 1)),
  started_at        TEXT NOT NULL CHECK (started_at IS strftime('%Y-%m-%dT%H:%M:%SZ', started_at)),
  finished_at       TEXT CHECK (finished_at IS strftime('%Y-%m-%dT%H:%M:%SZ', finished_at)),
  work_completed    INTEGER NOT NULL DEFAULT 0 CHECK (work_completed >= 0),
  work_failed       INTEGER NOT NULL DEFAULT 0 CHECK (work_failed >= 0),
  -- 1 if nothing was left to do and it had read the latest days of every kind of data itself.
  up_to_date        INTEGER NOT NULL DEFAULT 0 CHECK (up_to_date IN (0, 1)),
  recovery_s        REAL,
  elapsed_s         REAL,
  peak_memory_mib   REAL,
  open_work_before  INTEGER,
  open_work_after   INTEGER,
  database_growth_bytes INTEGER,
  CHECK ((state = 'running') = (finished_at IS NULL)),
  CHECK (state IN ('running', 'finished') OR stop_reason IS NOT NULL)
) STRICT;
--> statement
-- What is to be done. A finished item is kept for 30 days, one that needs the owner until then.
CREATE TABLE sync_work (
  work_id       INTEGER PRIMARY KEY,
  source_id     INTEGER NOT NULL REFERENCES meta_sources,
  kind          TEXT NOT NULL CHECK (kind IN ('window', 'detail', 'recording', 'interpret')),
  operation     TEXT NOT NULL,
  identity_key  TEXT,  -- one record
  batch_id      INTEGER REFERENCES meta_ingestion_batches,  -- everything one batch has read
  window_start  TEXT CHECK (window_start IS date(window_start)),
  window_end    TEXT CHECK (window_end IS date(window_end)),
  next_offset   INTEGER NOT NULL DEFAULT 0 CHECK (next_offset >= 0),  -- records already saved
  workload      TEXT NOT NULL CHECK (workload IN ('incremental', 'backfill', 'reconciliation')),
  period_end    TEXT NOT NULL CHECK (period_end IS date(period_end)),  -- newest first
  -- A parent is always older, so there can be no cycle.
  depends_on    INTEGER REFERENCES sync_work ON DELETE SET NULL CHECK (depends_on < work_id),
  state         TEXT NOT NULL CHECK (state IN
    ('pending', 'running', 'completed', 'failed', 'review', 'cancelled')),
  reason        TEXT,  -- a fixed code
  attempts      INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),  -- that ended without the result
  eligible_at   REAL NOT NULL DEFAULT 0,
  created_at    TEXT NOT NULL CHECK (created_at IS strftime('%Y-%m-%dT%H:%M:%SZ', created_at)),
  updated_at    TEXT NOT NULL CHECK (updated_at IS strftime('%Y-%m-%dT%H:%M:%SZ', updated_at)),
  CHECK ((kind = 'window') = (window_start IS NOT NULL)),
  CHECK ((window_start IS NULL) = (window_end IS NULL)),
  CHECK (window_start IS NULL OR window_start <= window_end),
  CHECK ((kind IN ('detail', 'recording')) <= (identity_key IS NOT NULL)),
  CHECK ((batch_id IS NOT NULL) = (kind = 'interpret' AND identity_key IS NULL)),
  CHECK (state IN ('pending', 'running', 'completed') OR reason IS NOT NULL)
) STRICT;
--> statement
-- The same work is never waiting twice, and what needs the owner is not simply added again.
CREATE UNIQUE INDEX sync_work_open ON sync_work
  (source_id, kind, operation, coalesce(identity_key, ''), coalesce(window_start, ''),
   coalesce(window_end, ''), coalesce(batch_id, 0))
  WHERE state IN ('pending', 'running', 'failed', 'review');
--> statement
CREATE INDEX sync_work_next ON sync_work (state, workload, period_end);
--> statement
CREATE INDEX sync_work_parent ON sync_work (depends_on) WHERE depends_on IS NOT NULL;
--> statement
-- Which activities have an item already?
CREATE INDEX sync_work_entity ON sync_work (source_id, operation, identity_key)
  WHERE identity_key IS NOT NULL;
--> statement
CREATE INDEX sync_work_batch ON sync_work (batch_id) WHERE batch_id IS NOT NULL;
--> statement
-- One physical attempt to reach the provider, written before it is sent. Without an answer it
-- stays 'unknown' and counts like any other. Kept for 30 days.
CREATE TABLE sync_requests (
  request_id     INTEGER PRIMARY KEY,
  run_id         INTEGER NOT NULL REFERENCES sync_runs,
  work_id        INTEGER REFERENCES sync_work ON DELETE SET NULL,
  category       TEXT NOT NULL CHECK (category IN ('json', 'file', 'token')),
  operation      TEXT NOT NULL,
  workload       TEXT NOT NULL CHECK (workload IN ('incremental', 'backfill', 'reconciliation')),
  dispatched_at  TEXT NOT NULL CHECK (dispatched_at IS strftime('%Y-%m-%dT%H:%M:%SZ', dispatched_at)),
  counted_at     REAL NOT NULL,  -- the same time, corrected if the clock was changed later
  outcome        TEXT NOT NULL DEFAULT 'unknown',  -- 'ok' or a failure category
  http_status    INTEGER,
  seconds        REAL,
  bytes          INTEGER
) STRICT;
--> statement
CREATE INDEX sync_requests_time ON sync_requests (counted_at);
--> statement
CREATE INDEX sync_requests_run ON sync_requests (run_id);
--> statement
CREATE INDEX sync_requests_work ON sync_requests (work_id) WHERE work_id IS NOT NULL;
--> statement
-- What has been asked for, by day. No row means never asked. This says nothing about what the
-- provider has, only what it answered.
CREATE TABLE sync_coverage (
  source_id     INTEGER NOT NULL REFERENCES meta_sources,
  operation     TEXT NOT NULL,
  local_date    TEXT NOT NULL CHECK (local_date IS date(local_date)),
  completed_at  TEXT CHECK (completed_at IS strftime('%Y-%m-%dT%H:%M:%SZ', completed_at)),
  completed_on  TEXT CHECK (completed_on IS date(completed_on)),  -- this computer's date then
  -- In the last complete read. 0 is empty. NULL is unknown: this read had something without a
  -- usable date, or that the owner has deleted, and it could belong to this day.
  records       INTEGER CHECK (records >= 0),
  attempted_at  TEXT NOT NULL CHECK (attempted_at IS strftime('%Y-%m-%dT%H:%M:%SZ', attempted_at)),
  outcome       TEXT NOT NULL CHECK (outcome IN ('complete', 'partial', 'failed')),  -- last attempt
  reason        TEXT,
  PRIMARY KEY (source_id, operation, local_date),
  CHECK (completed_at IS NOT NULL OR records IS NULL),
  CHECK ((completed_at IS NULL) = (completed_on IS NULL)),
  CHECK ((outcome = 'complete') = (reason IS NULL)),
  CHECK (outcome <> 'complete' OR completed_at IS NOT NULL)
) STRICT, WITHOUT ROWID;
--> statement
-- A complete later read of the days of a record did not have it. One row for each read, so that
-- saving a result twice counts once. If the record is read again later, the earlier rows stop
-- counting and stay as history. Nothing is ever deleted because of an absence.
CREATE TABLE sync_absence_checks (
  raw_record_id  INTEGER NOT NULL REFERENCES raw_records ON DELETE CASCADE,
  batch_id       INTEGER NOT NULL REFERENCES meta_ingestion_batches,
  checked_at     TEXT NOT NULL CHECK (checked_at IS strftime('%Y-%m-%dT%H:%M:%SZ', checked_at)),
  PRIMARY KEY (raw_record_id, batch_id)
) STRICT, WITHOUT ROWID;
--> statement
CREATE INDEX sync_absence_batch ON sync_absence_checks (batch_id);
--> statement
-- Which work a batch belongs to. Reading one window can take several batches.
ALTER TABLE meta_ingestion_batches
  ADD COLUMN sync_work_id INTEGER REFERENCES sync_work ON DELETE SET NULL;
--> statement
CREATE INDEX meta_batches_work ON meta_ingestion_batches (sync_work_id)
  WHERE sync_work_id IS NOT NULL;
--> statement
-- When was there last an answer for this kind of data?
CREATE INDEX meta_batches_complete ON meta_ingestion_batches (operation, batch_id)
  WHERE state = 'complete';
--> statement
-- Does a recording belong to its activity? One row for each revision of the file, each version
-- of the activity it was compared with, and each version of the rules. Never updated.
CREATE TABLE core_recording_checks (
  check_id                INTEGER PRIMARY KEY,
  raw_revision_id         INTEGER NOT NULL REFERENCES raw_record_revisions ON DELETE CASCADE,
  observation_version_id  INTEGER NOT NULL REFERENCES core_observation_versions ON DELETE CASCADE,
  rules                   TEXT NOT NULL,
  rules_sha256            TEXT NOT NULL CHECK (length(rules_sha256) = 64),
  outcome                 TEXT NOT NULL CHECK (outcome IN
    ('verified', 'partially_verified', 'review_required', 'conflict', 'unsupported')),
  evidence                TEXT NOT NULL CHECK (json_valid(evidence)),  -- differences, not values
  checked_at              TEXT NOT NULL CHECK (checked_at IS strftime('%Y-%m-%dT%H:%M:%SZ', checked_at)),
  UNIQUE (raw_revision_id, observation_version_id, rules)
) STRICT;
--> statement
CREATE INDEX core_recording_checks_version ON core_recording_checks (observation_version_id);
--> statement
-- For each stored file: the result of its newest check, and whether the samples in use are
-- still the ones that this file and that result stand for.
CREATE VIEW core_recording_states AS
SELECT s.*, used_revision_id IS NOT NULL AND
         (used_revision_id <> newest_revision_id
          OR outcome NOT IN ('verified', 'partially_verified')) AS outdated
FROM (
  SELECT r.source_id, r.identity_key, r.current_revision_id AS newest_revision_id,
         coalesce((SELECT k.outcome FROM core_recording_checks k
                   WHERE k.raw_revision_id = r.current_revision_id
                   ORDER BY k.check_id DESC LIMIT 1), 'unchecked') AS outcome,
         o.observation_id, c.raw_revision_id AS used_revision_id
  FROM raw_records r
  LEFT JOIN core_observations o
    ON o.source_id = r.source_id AND o.domain = 'activity' AND o.identity_key = r.identity_key
  LEFT JOIN core_activity_recordings c ON c.observation_id = o.observation_id
  WHERE r.operation = 'original_file'
) s;
