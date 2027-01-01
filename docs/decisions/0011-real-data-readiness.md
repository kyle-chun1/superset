# 11. Readiness for real data

**Changed by [decision 12](0012-security-hardening.md):** the list of deletions, tests of restorations, keys, and the encryption of disks.

**Status:** The 40 decisions behind this are the owner's ([specification](../milestones/m2.6-specification.md), December 2026). How they
are built is described here. Not merged yet.

**Context.** Before one real measurement is stored, it must be possible to lose the computer without losing the data, to delete something
for good, and to notice damage. And the first use of Garmin must not go further than the owner has said.

**Decision.** Everything that protects or removes data is in `R/maintenance/`, behind one command for the owner,
`superset_admin.R`. It shares the locks of synchronization, so only one of them can write at a time. Live use goes through stages that the
owner authorizes one by one. Use is described in [backup and recovery](../backup-and-recovery.md) and
[synchronization](../integrations/synchronization.md#stages-of-the-first-live-use).

## Choices made while building

| Question | Choice | Not taken, and why |
|---|---|---|
| Archive | `VACUUM INTO`, then a small tar file streamed into `age` | An unencrypted archive on the backup disk. A tar library, which accepts more than is needed |
| Checking a backup | Size and hash of what is on the disk. Opening it only with the owner's identity | A key on the computer that checks automatically: the earlier proposal, not approved |
| Destination | A folder with a random number that the database knows | A path alone: an empty folder could stand where the disk should be |
| Ledger | A complete encrypted file for each state, written first | One growing file: an interruption could damage all of it |
| A lost older ledger file | No obstacle, since the newest is complete. A changed one stops everything | Requiring all: one lost old file would block every restoration |
| Protection of history | Triggers, and one row that opens them inside a transaction. A constraint makes it impossible to commit while that row exists | Dropping triggers for a deletion: a crash could leave them off |
| Suspension | A small file beside the database | A table: it cannot be read if the database is damaged |
| Redaction | The revision keeps its number and is marked | A new revision: it would look like a change at Garmin |
| Interrupted exchange of files | A journal and steps that look at what is there | Copying over the active file |
| Decoder isolation | `sandbox-exec` on macOS, `bwrap` on Linux, probed before use. Without it, real files are refused | Memory and time limits only, as before |
| Permission for live use | A constant in the code for each stage, and a row in the database made by the owner's confirmation. Each request is compared with it | One switch for everything |

## Limits of these protections

- `sandbox-exec` is called deprecated by Apple, but works on the tested version, macOS 27.2.1. The probe notices if it stops working.
- On Linux, `bwrap` needs unprivileged user namespaces.
- Somebody with the owner's account can change everything, including the triggers. They protect against mistakes and other programs.
- A fingerprint of the time zone tables shows that they changed. It cannot bring the old ones back.
- Removing a suppression, so that a deleted item may return, is not built.
- `garmin_check.R` and `garmin_fit_check.R` are older ways to contact Garmin that no stage counts. Their `--live` is switched off.
- If the active database cannot be read at all, an interrupted deletion whose ledger was not written yet is unknown to a
  restoration. Such a deletion was never reported as done.
- After a restart of the computer, a clock that was set back cannot be told from time that has not passed yet.

## Where each decision is built

| Decision | Where |
|---|---|
| A1 to A3, A5 | `archive.R`, `backup.R`, `age.R`, `destination.R` |
| A4 | `backup.R`, `removal.R`, `admin.R`. Nothing runs by itself |
| A6 | `R/database/initialize.R` |
| B1, B5, B6 | `deletion.R`, `admin.R` |
| B2 | `restore.R`, `removal.R` |
| B3 | `ledger.R` |
| B4 | `redaction.R` |
| C1 | `migrations/0006_real_data_readiness.sql` |
| C2 | `R/normalization/timezone.R` |
| C3, C4 | `integrity.R`, `suspension.R` |
| D1 | `R/api/access.R` |
| D2 | `errors.R`, and fixed texts everywhere |
| D3 | `R/integrations/garmin/`, `R/sync/coordinator.R` |
| D4 | `R/recordings/isolation.R` |
| E1 | [Garmin](../integrations/garmin.md) |
| E2 to E5 | `R/sync/settings.R`, `plan.R`, `run.R`, `status.R` |
| F1 to F6 | [Validation of measurements](../database/measurement-validation.md). Evidence needs live stages |
| G1 to G4 | `R/sync/stages.R`, `restore.R` |
| H1 to H3 | Benchmark, a later part of M2.6 |
| I1, I2 | Reports in `docs/milestones/` |
