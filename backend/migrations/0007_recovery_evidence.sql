-- What exactly a backup and a test of a restoration were, so that a live stage can depend on it.
-- The design is in docs/decisions/0012-security-hardening.md.

-- Of the description inside the encrypted file. NULL: made before this was recorded.
ALTER TABLE meta_backups
  ADD COLUMN manifest_sha256 TEXT CHECK (length(manifest_sha256) = 64);
--> statement
ALTER TABLE meta_backups
  ADD COLUMN ledger_sha256 TEXT CHECK (length(ledger_sha256) = 64);
--> statement
-- Short hashes of the public keys.
ALTER TABLE meta_backups ADD COLUMN recipients TEXT;
--> statement
-- What was really opened in the test. NULL: tested before this was recorded.
ALTER TABLE meta_restore_tests
  ADD COLUMN backup_sha256 TEXT CHECK (length(backup_sha256) = 64);
--> statement
ALTER TABLE meta_restore_tests
  ADD COLUMN manifest_sha256 TEXT CHECK (length(manifest_sha256) = 64);
--> statement
ALTER TABLE meta_restore_tests
  ADD COLUMN ledger_sha256 TEXT CHECK (length(ledger_sha256) = 64);
--> statement
-- The backup, the keys, the ledger and the disks that the owner's authorization rests on. NULL:
-- authorized before this was recorded, and of no use any more.
ALTER TABLE meta_stage_authorizations
  ADD COLUMN evidence TEXT CHECK (json_valid(evidence));
