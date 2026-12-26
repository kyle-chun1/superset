# 2. Small forward-only migration runner

**Status:** Accepted in M1.1

**Context.** RSQLite runs one statement at a time and drops the rest with only a warning.
Splitting SQL on `;` breaks triggers.

**Decision.** Numbered SQL files whose statements are separated by a `--> statement` line.
Each file runs in one `BEGIN IMMEDIATE` transaction that also records its checksum. The
runner stops on warnings, transaction control inside a migration, foreign key violations,
and history that does not match the files.

**Consequences.** No extra dependency, and a failure never leaves a half-applied schema.
Migrations that need `PRAGMA foreign_keys = OFF` are not supported yet. Undoing a migration
means restoring a backup.
