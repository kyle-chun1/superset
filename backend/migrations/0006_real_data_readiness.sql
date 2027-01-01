-- Backup, deletion, redaction, integrity and live stages (M2.6).
-- The design is in docs/decisions/0011-real-data-readiness.md.

-- Which time zone tables R used. The fingerprint is a hash over the files.
CREATE TABLE meta_timezone_rules (
  timezone_rules_id  INTEGER PRIMARY KEY,
  fingerprint        TEXT NOT NULL UNIQUE CHECK (length(fingerprint) = 64),
  version            TEXT,  -- as the tables state it, such as '2024a'
  origin             TEXT NOT NULL CHECK (origin IN ('bundled', 'system', 'configured')),
  r_version          TEXT NOT NULL,
  first_used_at      TEXT NOT NULL CHECK (first_used_at IS strftime('%Y-%m-%dT%H:%M:%SZ', first_used_at))
) STRICT;
--> statement
-- The tables a version was made with. NULL: before they were recorded.
ALTER TABLE core_observation_versions
  ADD COLUMN timezone_rules_id INTEGER REFERENCES meta_timezone_rules;
--> statement
-- The tables with which the current version was last found correct.
ALTER TABLE core_observations
  ADD COLUMN timezone_rules_id INTEGER REFERENCES meta_timezone_rules;
--> statement
-- Each state of the deletion ledger outside the database. The hash is that of the encrypted
-- file, and is noted before the file is published.
CREATE TABLE meta_ledger_generations (
  generation    INTEGER PRIMARY KEY CHECK (generation >= 1),
  sha256        TEXT CHECK (length(sha256) = 64),
  recipients    TEXT,  -- short hashes of the public keys
  created_at    TEXT NOT NULL CHECK (created_at IS strftime('%Y-%m-%dT%H:%M:%SZ', created_at)),
  published_at  TEXT CHECK (published_at IS strftime('%Y-%m-%dT%H:%M:%SZ', published_at)),
  CHECK (published_at IS NULL OR (sha256 IS NOT NULL AND recipients IS NOT NULL))
) STRICT;
--> statement
ALTER TABLE meta_deletions
  ADD COLUMN generation INTEGER REFERENCES meta_ledger_generations;
--> statement
-- Were freed pages and the WAL file cleaned after it?
ALTER TABLE meta_deletions
  ADD COLUMN cleanup TEXT CHECK (cleanup IN ('complete', 'incomplete'));
--> statement
-- Fields removed from history, for deletions with the cause 'privacy_policy'.
CREATE TABLE meta_redactions (
  deletion_id     TEXT NOT NULL REFERENCES meta_deletions,
  operation       TEXT NOT NULL,
  field_path      TEXT NOT NULL,
  privacy_policy  TEXT NOT NULL,  -- the first version without the field
  PRIMARY KEY (deletion_id, operation, field_path)
) STRICT, WITHOUT ROWID;
--> statement
-- These revisions are no longer exactly what was saved from the provider's answer.
CREATE TABLE meta_redacted_revisions (
  raw_revision_id  INTEGER NOT NULL REFERENCES raw_record_revisions ON DELETE CASCADE,
  deletion_id      TEXT NOT NULL REFERENCES meta_deletions,
  PRIMARY KEY (raw_revision_id, deletion_id)
) STRICT, WITHOUT ROWID;
--> statement
-- Encrypted backups that were made and verified. The files are elsewhere.
CREATE TABLE meta_backups (
  backup_id          TEXT PRIMARY KEY,
  kind               TEXT NOT NULL CHECK (kind IN ('routine', 'migration', 'live_stage')),
  created_at         TEXT NOT NULL CHECK (created_at IS strftime('%Y-%m-%dT%H:%M:%SZ', created_at)),
  sha256             TEXT NOT NULL CHECK (length(sha256) = 64),
  bytes              INTEGER NOT NULL CHECK (bytes > 0),
  ledger_generation  INTEGER NOT NULL CHECK (ledger_generation >= 0),
  seconds            REAL NOT NULL,
  held_for           TEXT,  -- why it may not be removed yet
  removed_at         TEXT CHECK (removed_at IS strftime('%Y-%m-%dT%H:%M:%SZ', removed_at))
) STRICT, WITHOUT ROWID;
--> statement
-- Complete tests of a restoration, with the public key that belongs to the identity used.
CREATE TABLE meta_restore_tests (
  restore_test_id  INTEGER PRIMARY KEY,
  backup_id        TEXT NOT NULL,
  recipient        TEXT NOT NULL,
  tested_at        TEXT NOT NULL CHECK (tested_at IS strftime('%Y-%m-%dT%H:%M:%SZ', tested_at)),
  seconds          REAL NOT NULL
) STRICT;
--> statement
-- Checks of stored data. Counts only.
CREATE TABLE meta_integrity_checks (
  check_id     INTEGER PRIMARY KEY,
  kind         TEXT NOT NULL CHECK (kind IN ('quick', 'full', 'content')),
  state        TEXT NOT NULL CHECK (state IN ('running', 'complete', 'interrupted')),
  started_at   TEXT NOT NULL CHECK (started_at IS strftime('%Y-%m-%dT%H:%M:%SZ', started_at)),
  finished_at  TEXT CHECK (finished_at IS strftime('%Y-%m-%dT%H:%M:%SZ', finished_at)),
  progress     INTEGER NOT NULL DEFAULT 0,  -- last revision looked at
  data_state   TEXT NOT NULL,  -- another text after every new revision, version or deletion
  findings     TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(findings)),
  CHECK ((state = 'complete') <= (finished_at IS NOT NULL))
) STRICT;
--> statement
-- What the owner has allowed once. A restored database gets a new `instance`, so nothing in it
-- is allowed any more.
CREATE TABLE meta_stage_authorizations (
  authorization_id  TEXT PRIMARY KEY,
  stage             TEXT NOT NULL CHECK (stage IN ('G1', 'G2', 'G3', 'G4', 'G5', 'G6')),
  instance          TEXT NOT NULL,
  code_sha256       TEXT NOT NULL CHECK (length(code_sha256) = 64),
  window_start      TEXT CHECK (window_start IS date(window_start)),
  window_end        TEXT CHECK (window_end IS date(window_end)),
  operations        TEXT NOT NULL CHECK (json_valid(operations)),
  max_requests      INTEGER NOT NULL CHECK (max_requests > 0),
  max_files         INTEGER NOT NULL CHECK (max_files >= 0),
  max_tokens        INTEGER NOT NULL CHECK (max_tokens > 0),
  max_executions    INTEGER NOT NULL CHECK (max_executions > 0),
  executions        INTEGER NOT NULL DEFAULT 0 CHECK (executions BETWEEN 0 AND max_executions),
  created_at        TEXT NOT NULL CHECK (created_at IS strftime('%Y-%m-%dT%H:%M:%SZ', created_at)),
  -- The time in which it can be used. Both move together when the clock is changed.
  began_at          REAL NOT NULL,
  expires_at        REAL NOT NULL,
  -- Everything stored from here on is looked at when an execution ends, also if one died before.
  first_revision_id INTEGER NOT NULL CHECK (first_revision_id > 0),
  ended_at          TEXT CHECK (ended_at IS strftime('%Y-%m-%dT%H:%M:%SZ', ended_at)),
  end_reason        TEXT,
  accepted_at       TEXT CHECK (accepted_at IS strftime('%Y-%m-%dT%H:%M:%SZ', accepted_at)),  -- by the owner, after the result
  CHECK ((window_start IS NULL) = (stage = 'G1')),
  CHECK ((window_start IS NULL) = (window_end IS NULL)),
  CHECK (window_start IS NULL OR window_start <= window_end),
  CHECK ((ended_at IS NULL) = (end_reason IS NULL))
) STRICT, WITHOUT ROWID;
--> statement
ALTER TABLE sync_runs ADD COLUMN authorization_id TEXT REFERENCES meta_stage_authorizations;
--> statement
CREATE INDEX sync_runs_authorization ON sync_runs (authorization_id)
  WHERE authorization_id IS NOT NULL;
--> statement
-- 1 if only some kinds of data were asked for, so the run does not stand for a complete one.
ALTER TABLE sync_runs ADD COLUMN selection INTEGER NOT NULL DEFAULT 0 CHECK (selection IN (0, 1));
--> statement
-- While a row is here, history can be changed. The row cannot be committed: `gone` refers to
-- something that does not exist, which is checked at the end of the transaction. So the exception
-- ends with the transaction, also after a crash.
CREATE TABLE meta_history_exception (
  deletion_id  TEXT PRIMARY KEY REFERENCES meta_deletions,
  gone         TEXT NOT NULL DEFAULT 'before the commit' CHECK (gone = 'before the commit')
    REFERENCES meta_backups (backup_id) DEFERRABLE INITIALLY DEFERRED
) STRICT, WITHOUT ROWID;
--> statement
-- Only for a deletion or redaction that has begun and has not ended.
CREATE TRIGGER meta_history_exception_allowed BEFORE INSERT ON meta_history_exception
WHEN NOT EXISTS (SELECT 1 FROM meta_deletions
                 WHERE deletion_id = NEW.deletion_id AND completed_at IS NULL)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
-- History is added to and never changed. What is mutable by design (pointers, times of reading,
-- batches, current values) is not listed here.
CREATE TRIGGER raw_record_revisions_no_update BEFORE UPDATE ON raw_record_revisions
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER raw_record_revisions_no_delete BEFORE DELETE ON raw_record_revisions
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER raw_sample_blocks_no_update BEFORE UPDATE ON raw_sample_blocks
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER raw_sample_blocks_no_delete BEFORE DELETE ON raw_sample_blocks
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER raw_validations_no_update BEFORE UPDATE ON raw_validations
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER raw_validations_no_delete BEFORE DELETE ON raw_validations
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER raw_validation_issues_no_update BEFORE UPDATE ON raw_validation_issues
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER raw_validation_issues_no_delete BEFORE DELETE ON raw_validation_issues
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER core_observation_versions_no_update BEFORE UPDATE ON core_observation_versions
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER core_observation_versions_no_delete BEFORE DELETE ON core_observation_versions
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER core_observation_lineage_no_update BEFORE UPDATE ON core_observation_lineage
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER core_observation_lineage_no_delete BEFORE DELETE ON core_observation_lineage
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER core_recording_checks_no_update BEFORE UPDATE ON core_recording_checks
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER core_recording_checks_no_delete BEFORE DELETE ON core_recording_checks
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER raw_retrievals_no_delete BEFORE DELETE ON raw_retrievals
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
-- INSERT OR REPLACE removes the old row without the triggers above.
CREATE TRIGGER raw_record_revisions_no_replace BEFORE INSERT ON raw_record_revisions
WHEN EXISTS (
  SELECT 1 FROM raw_record_revisions
  WHERE raw_revision_id = NEW.raw_revision_id
    OR (raw_record_id = NEW.raw_record_id AND revision_number = NEW.revision_number))
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER raw_sample_blocks_no_replace BEFORE INSERT ON raw_sample_blocks
WHEN EXISTS (
  SELECT 1 FROM raw_sample_blocks
  WHERE raw_revision_id = NEW.raw_revision_id AND block_kind = NEW.block_kind)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER core_observation_versions_no_replace BEFORE INSERT ON core_observation_versions
WHEN EXISTS (
  SELECT 1 FROM core_observation_versions
  WHERE observation_version_id = NEW.observation_version_id
    OR (observation_id = NEW.observation_id AND version_number = NEW.version_number))
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER core_observation_lineage_no_replace BEFORE INSERT ON core_observation_lineage
WHEN EXISTS (
  SELECT 1 FROM core_observation_lineage
  WHERE observation_version_id = NEW.observation_version_id
    AND raw_revision_id = NEW.raw_revision_id)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER raw_validations_no_replace BEFORE INSERT ON raw_validations
WHEN EXISTS (
  SELECT 1 FROM raw_validations
  WHERE raw_validation_id = NEW.raw_validation_id
    OR (raw_revision_id = NEW.raw_revision_id AND pipeline_version_id = NEW.pipeline_version_id))
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER raw_validation_issues_no_replace BEFORE INSERT ON raw_validation_issues
WHEN EXISTS (
  SELECT 1 FROM raw_validation_issues
  WHERE raw_validation_id = NEW.raw_validation_id AND field_path = NEW.field_path
    AND issue_code = NEW.issue_code)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER core_recording_checks_no_replace BEFORE INSERT ON core_recording_checks
WHEN EXISTS (
  SELECT 1 FROM core_recording_checks
  WHERE check_id = NEW.check_id
    OR (raw_revision_id = NEW.raw_revision_id
        AND observation_version_id = NEW.observation_version_id AND rules = NEW.rules))
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER meta_pipeline_versions_no_replace BEFORE INSERT ON meta_pipeline_versions
WHEN EXISTS (
  SELECT 1 FROM meta_pipeline_versions
  WHERE pipeline_version_id = NEW.pipeline_version_id
    OR (privacy_policy = NEW.privacy_policy AND serialization = NEW.serialization
        AND validation = NEW.validation AND dictionary = NEW.dictionary
        AND normalization = NEW.normalization))
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER meta_timezone_rules_no_replace BEFORE INSERT ON meta_timezone_rules
WHEN EXISTS (
  SELECT 1 FROM meta_timezone_rules
  WHERE timezone_rules_id = NEW.timezone_rules_id OR fingerprint = NEW.fingerprint)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER meta_timezone_rules_no_update BEFORE UPDATE ON meta_timezone_rules
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER raw_records_no_new_identity
BEFORE UPDATE OF raw_record_id, source_id, operation, domain, identity_key ON raw_records
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER core_observations_no_new_identity
BEFORE UPDATE OF observation_id, source_id, domain, identity_key ON core_observations
WHEN NOT EXISTS (SELECT 1 FROM meta_history_exception)
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
--> statement
CREATE TRIGGER meta_pipeline_versions_no_update BEFORE UPDATE ON meta_pipeline_versions
BEGIN
  SELECT RAISE(ABORT, 'history is protected');
END;
