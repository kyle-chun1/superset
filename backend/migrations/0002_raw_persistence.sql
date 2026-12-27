-- M2.2. Local sources, rules used, batches, deletion trace, and the raw layer.
-- Every table is described in docs/database/schema.md. Checks use IS where NULL is
-- allowed, because a CHECK that evaluates to NULL passes.
CREATE TABLE meta_sources (
  source_id    INTEGER PRIMARY KEY,
  source_key   TEXT NOT NULL UNIQUE CHECK (source_key <> ''),  -- 'garmin', 'manual'
  kind         TEXT NOT NULL CHECK (kind IN ('provider', 'manual')),
  created_at   TEXT NOT NULL CHECK (created_at IS strftime('%Y-%m-%dT%H:%M:%SZ', created_at))
) STRICT;
--> statement
CREATE TABLE meta_pipeline_versions (
  pipeline_version_id   INTEGER PRIMARY KEY,
  privacy_policy        TEXT NOT NULL,
  serialization         TEXT NOT NULL,
  validation            TEXT NOT NULL,
  dictionary            TEXT NOT NULL,  -- 'none' until M2.3
  normalization         TEXT NOT NULL,  -- 'none' until M2.3
  definitions_sha256    TEXT NOT NULL CHECK (length(definitions_sha256) = 64),  -- of the definition files
  first_used_at         TEXT NOT NULL CHECK (first_used_at IS strftime('%Y-%m-%dT%H:%M:%SZ', first_used_at)),
  UNIQUE (privacy_policy, serialization, validation, dictionary, normalization)
) STRICT;
--> statement
CREATE TABLE meta_ingestion_batches (
  batch_id             INTEGER PRIMARY KEY,
  source_id            INTEGER NOT NULL REFERENCES meta_sources,
  operation            TEXT NOT NULL,
  window_start         TEXT CHECK (window_start IS date(window_start)),  -- none for single activities
  window_end           TEXT CHECK (window_end IS date(window_end)),
  state                TEXT NOT NULL CHECK (state IN
    ('running', 'complete', 'partial', 'failed', 'cancelled', 'interrupted')),
  stop_reason          TEXT,  -- fixed codes only
  started_at           TEXT NOT NULL CHECK (started_at IS strftime('%Y-%m-%dT%H:%M:%SZ', started_at)),
  last_progress_at     TEXT NOT NULL CHECK (last_progress_at IS strftime('%Y-%m-%dT%H:%M:%SZ', last_progress_at)),
  finished_at          TEXT CHECK (finished_at IS strftime('%Y-%m-%dT%H:%M:%SZ', finished_at)),
  pages_committed      INTEGER NOT NULL DEFAULT 0 CHECK (pages_committed >= 0),
  records_received     INTEGER NOT NULL DEFAULT 0 CHECK (records_received >= 0),
  records_unchanged    INTEGER NOT NULL DEFAULT 0 CHECK (records_unchanged >= 0),
  revisions_added      INTEGER NOT NULL DEFAULT 0 CHECK (revisions_added >= 0),
  records_quarantined  INTEGER NOT NULL DEFAULT 0 CHECK (records_quarantined >= 0),
  records_suppressed   INTEGER NOT NULL DEFAULT 0 CHECK (records_suppressed >= 0),
  unlisted_fields      INTEGER NOT NULL DEFAULT 0 CHECK (unlisted_fields >= 0),  -- count, never names
  CHECK ((state = 'running') = (finished_at IS NULL)),
  CHECK ((window_start IS NULL) = (window_end IS NULL)),
  CHECK (window_start IS NULL OR window_start <= window_end)
) STRICT;
--> statement
CREATE UNIQUE INDEX meta_batches_one_running
  ON meta_ingestion_batches (source_id, operation) WHERE state = 'running';
--> statement
CREATE INDEX meta_batches_history ON meta_ingestion_batches (source_id, operation, started_at);
--> statement
CREATE TABLE meta_deletions (
  deletion_id   TEXT PRIMARY KEY CHECK (length(deletion_id) = 36),  -- random UUID, also in the ledger
  cause         TEXT NOT NULL CHECK (cause IN ('owner_request', 'privacy_policy')),
  requested_at  TEXT NOT NULL CHECK (requested_at IS strftime('%Y-%m-%dT%H:%M:%SZ', requested_at)),
  completed_at  TEXT CHECK (completed_at IS strftime('%Y-%m-%dT%H:%M:%SZ', completed_at))
) STRICT, WITHOUT ROWID;
--> statement
CREATE TABLE meta_deletion_suppressions (
  source_id     INTEGER NOT NULL REFERENCES meta_sources,
  domain        TEXT NOT NULL,
  identity_key  TEXT NOT NULL,  -- same form as raw_records.identity_key
  deletion_id   TEXT NOT NULL REFERENCES meta_deletions,
  PRIMARY KEY (source_id, domain, identity_key)
) STRICT, WITHOUT ROWID;
--> statement
CREATE TABLE raw_records (
  raw_record_id        INTEGER PRIMARY KEY,
  source_id            INTEGER NOT NULL REFERENCES meta_sources,
  operation            TEXT NOT NULL,
  domain               TEXT NOT NULL,
  identity_key         TEXT NOT NULL CHECK (
    identity_key GLOB 'id:?*' OR identity_key GLOB 'date:?*' OR identity_key GLOB 'time:?*'
    OR identity_key GLOB 'new:?*' OR identity_key GLOB 'unresolved:?*'),
  current_revision_id  INTEGER,  -- empty only inside a transaction
  UNIQUE (source_id, operation, identity_key),
  FOREIGN KEY (raw_record_id, current_revision_id)
    REFERENCES raw_record_revisions (raw_record_id, raw_revision_id)
) STRICT;
--> statement
CREATE INDEX raw_records_entity ON raw_records (source_id, domain, identity_key);
--> statement
CREATE TABLE raw_record_revisions (
  raw_revision_id        INTEGER PRIMARY KEY,
  raw_record_id          INTEGER NOT NULL REFERENCES raw_records ON DELETE CASCADE,
  revision_number        INTEGER NOT NULL CHECK (revision_number >= 1),  -- order of saving
  change_cause           TEXT NOT NULL CHECK (change_cause IN
    ('initial', 'provider', 'policy', 'serialization', 'undetermined', 'redaction')),
  arrival                TEXT NOT NULL CHECK (arrival IN ('in_order', 'late')),
  first_retrieved_at     TEXT NOT NULL CHECK (first_retrieved_at IS strftime('%Y-%m-%dT%H:%M:%SZ', first_retrieved_at)),
  source_updated_at_utc  TEXT CHECK (source_updated_at_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', source_updated_at_utc)),
  schema_reference       TEXT NOT NULL,
  pipeline_version_id    INTEGER NOT NULL REFERENCES meta_pipeline_versions,
  payload_sha256         TEXT NOT NULL CHECK (length(payload_sha256) = 64),
  payload                TEXT NOT NULL CHECK (json_valid(payload)),  -- filtered, serialized
  UNIQUE (raw_record_id, revision_number),
  UNIQUE (raw_record_id, raw_revision_id)
) STRICT;
--> statement
CREATE TABLE raw_retrievals (
  raw_revision_id   INTEGER NOT NULL REFERENCES raw_record_revisions ON DELETE CASCADE,
  batch_id          INTEGER NOT NULL REFERENCES meta_ingestion_batches,
  retrieved_at_utc  TEXT NOT NULL CHECK (retrieved_at_utc IS strftime('%Y-%m-%dT%H:%M:%SZ', retrieved_at_utc)),
  PRIMARY KEY (raw_revision_id, batch_id)
) STRICT, WITHOUT ROWID;
--> statement
CREATE INDEX raw_retrievals_batch ON raw_retrievals (batch_id);
--> statement
CREATE TABLE raw_validations (
  raw_validation_id    INTEGER PRIMARY KEY,
  raw_revision_id      INTEGER NOT NULL REFERENCES raw_record_revisions ON DELETE CASCADE,
  pipeline_version_id  INTEGER NOT NULL REFERENCES meta_pipeline_versions,
  outcome              TEXT NOT NULL CHECK (outcome IN ('valid', 'partial', 'quarantined')),
  validated_at         TEXT NOT NULL CHECK (validated_at IS strftime('%Y-%m-%dT%H:%M:%SZ', validated_at)),
  UNIQUE (raw_revision_id, pipeline_version_id)
) STRICT;
--> statement
CREATE INDEX raw_validations_problems ON raw_validations (outcome) WHERE outcome <> 'valid';
--> statement
CREATE TABLE raw_validation_issues (
  raw_validation_id  INTEGER NOT NULL REFERENCES raw_validations ON DELETE CASCADE,
  field_path         TEXT NOT NULL,  -- an allowlisted path, or '' for the whole record
  issue_code         TEXT NOT NULL,  -- a fixed code, never text from a provider
  PRIMARY KEY (raw_validation_id, field_path, issue_code)
) STRICT, WITHOUT ROWID;
