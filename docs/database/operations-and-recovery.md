# Operations and recovery

Part of the [database design](../data-model.md). Built parts are marked. The rest is design.

## Connection settings

| Setting | Scope | Today | Needed |
|---|---|---|---|
| `journal_mode = WAL` | Stored in the file | Set at creation, verified on every opening | Nothing |
| `synchronous = FULL` | Connection | Set and verified on every opening | Nothing |
| `foreign_keys = ON` | Connection | Set and verified | Nothing |
| Busy timeout 5 s | Connection | Set and verified | Nothing |
| `secure_delete = ON` | Connection | Off | For deletion and redaction |
| `fullfsync = ON` | Connection, macOS only | On for synchronization, off elsewhere | Consider for manual entries too. Without it macOS may keep written data in the drive's cache. No effect on Linux |

`with_database()` remains the only way to open a database. The file must be on a local disk, because WAL does
not work over a network file system.

RSQLite turns synchronization off by default, which the existing code already corrects.

## Writing and reading

SQLite in WAL mode allows many readers and one writer. The plan has two R processes: the Plumber API,
which handles one request at a time, and [synchronization](../integrations/synchronization.md), later started by a timer. The API alone therefore
does not make writes safe.

- **All writes use `with_transaction()`**, which exists and takes the write lock at once with `BEGIN IMMEDIATE`.
  Writers wait in line for up to 5 seconds.
- **Short.** One page of results, one manual entry, or one recording. No network, no model fitting and no
  file reading inside. Aim: under 1 second. Then a manual entry never waits for a whole import.
- **Fairness.** SQLite does not queue fairly. The worker pauses briefly between transactions.
- **Busy.** Try a whole transaction again at most twice, then report. Nothing is retried halfway.
- **One worker.** The index `meta_batches_one_running` refuses a second batch of the same kind, even from an
  accidental second process.
- **Readers** see one consistent state. A long analysis reads its input in one short transaction, closes it, and then
  calculates, because an open reader stops the WAL file from shrinking.
- **Checkpoints** stay automatic. After a large import, a truncating checkpoint runs.
- **Interrupted** work is rolled back by SQLite. The worker finds the unfinished batch and starts a new one from the last
  checkpoint.

No message broker, distributed lock or write server is needed. Only one synchronization can run: a lock of the operating system and a
lease in the database see to that, and every transaction of synchronization checks that it still owns the lease
([decision 10](../decisions/0010-synchronization.md)). Reading and other writers are not affected.

## Limits

To be set with evidence by the owning milestone. Each needs a test that exceeds it.

| Limit | Starting point | Milestone |
|---|---|---|
| Answer | 10 MB, 32 levels, 64 characters in one number. Built, with a test for each | M2.2 |
| Payload of one record | 64 KB after filtering, 12 levels, 2,000 members, 10,000 characters in one text. Built, with a test for each | M2.2 |
| Rows in one transaction | One recording: at most 50,000 samples, 5,000 laps. Built | M2.4 |
| Block, unpacked | 32 MiB, enforced while unpacking. Built, with a test | M2.4 |
| Packed, unpacked size and entries of an archive | [Built](../integrations/garmin-files.md#limits) | M2.4 |
| Requests and total time of a synchronization | [Set by the owner](../integrations/synchronization.md#limits). Built, with a test for each | M2.5 |
| Free disk space before import, migration and backup | At least twice the database | M2.2, M2.6 |
| Memory | Read samples by activity, never all | M2.4 |

## Queries

| Query | Rows returned | In the 100 ms target |
|---|---|---|
| Activities in one year, recent 20 runs | 20 to 500 | Yes |
| One activity with its extension | 1 | Yes |
| Laps of one activity | Up to 100 | Yes |
| Samples of a one-hour activity | About 3,600 | Yes |
| Samples of a very long activity | Up to 100,000 | No, own limit |
| Daily health for one year | 365 | Yes |
| Missing-value coverage of one metric | Under 10 | Yes |
| One exercise over all time | Up to 5,000 | Yes |
| Nutrition totals of one day, one year by day | 1, 365 | Yes |
| Weight over ten years | 5,000 | Yes |
| Source identity, current revision, revision history | 1, 1, up to 20 | Yes |
| Batches of a kind, quarantine | 50 | Yes |
| Inputs of a run, stale runs | Thousands, 50 | Yes |
| All samples of a year, for a model | Millions | **No.** Statistics work |

The existing goal of 200 ms (p95) for an API call includes R and JSON. The database target of 100 ms fits
inside it.

The query plans of these patterns were checked on the empty illustrative schema: each uses an index or primary key.
Only the exercise history also sorts. This shows the choice of index and **no speed**.

## Migrations

The [existing runner](../decisions/0002-explicit-migrations.md) already gives numbered files, one transaction for each,
checksums, refusal of changed or unknown files, a foreign key check and no downgrade.

| Requirement | State |
|---|---|
| Sequential, versioned, checksum, time | Exists. The checksum is MD5, which is enough to notice an accidental edit. Changing it would touch the applied record, for little benefit |
| Fresh database and upgrade | Exists. New domain tables start with `0002` and build on `0001` |
| Verified copy before migration | Built in M2.2, `R/database/backup.R`. Before each upgrade of a database with data: check, `VACUUM INTO` a private file, check that |
| Check afterwards | Built: integrity, foreign keys, and unchanged row counts of every existing table, before the commit |
| Automatic migration at start | Exists in development. It takes the copy first. Production already requires a deliberate step |
| Rebuilding a table | **Not supported.** SQLite needs foreign keys off to change a `CHECK` or key of a parent table, and that setting cannot change inside a transaction. Add support when first needed |
| Older application, newer database | Exists: refused |
| Failure | Rolled back, not recorded |
| Successful but wrong | Restore the copy. No reverse migration |
| Destructive step | Needs the owner's review of that file |

**Since M2.6 a database with real data is upgraded only after a verified encrypted backup.** Plain copies in `migration-copies/` are made only for test
databases. Older ones are listed and removed by `remove-leftovers`, after a confirmation.

## Backup

**This was the design of M2.1. What is built, and how to use it, is in [backup and recovery](../backup-and-recovery.md).** Different from the proposal below:
there is no key on the computer, so the daily check compares hashes, and both identities belong to the owner.

```mermaid
flowchart LR
  DB[(Live database)] -->|consistent copy| S[Private snapshot]
  S --> V{Checks pass?}
  V -->|no| X[Report. Keep older backups]
  V -->|yes| M[Manifest with hashes]
  M --> E[Encrypt]
  E --> O[(Other physical disk)]
  O --> H[Compare hash there, decrypt, check]
  H --> P[Remove backups older than 90 days]
  L[Deletion ledger] --> O
```

- **Consistent copy** with `VACUUM INTO` or SQLite's online backup, which RSQLite offers. Never a plain file copy.
- **Checks:** `integrity_check`, `foreign_key_check`, schema version and row counts.
- **Manifest:** identifier, time, schema version, SHA-256 of the database and of any approved artifact, format version, encryption
  method and recipient names (never a key), and verification result.
- **Never included:** the Garmin key, tokens, `.env`, temporary files, logs.
- **Old backups are removed only after a new one is verified.** The last verified backup is never removed.
- **The snapshot is not encrypted.** It is private, short-lived and deleted at once.

### Keys (**Owner**)

"Encrypted, with keys kept apart" and "every backup verified automatically" pull in different directions: checking
an encrypted copy needs a key on the server. Two recipients solve this.

| Key | Where | Use |
|---|---|---|
| Machine key | Server, private file, not in backups | Daily check and monthly restore test |
| Recovery key | Offline, with the owner. A printed copy is possible | Recovery when the server is gone |

Either opens a backup. Someone with only the backup disk has neither. Someone who controls the server
could read the live database anyway.

| Method | For | Against |
|---|---|---|
| **`age` (proposed)** | Small, several recipients, public-key encryption | A new system tool |
| restic | Encryption, retention and checks included | One repository password on the server, own format, more to learn |
| `sodium` in R | Already installed | We would design a file format ourselves |
| Encrypted disk only | Simple | Protects only a disk that is not mounted |

**If every key is lost, all backups are lost.** So the recovery key is tested at each restore drill. A new key is used for new
backups, and the old one is kept until the last backup made with it expires. No key was created.

### Restore

1. Copy the backup to a new place. Never over the live file.
2. Decrypt it and compare the hashes with the manifest.
3. Check the environment, integrity and schema version.
4. **Read the newest ledger and apply every deletion**, then check that none of the items is present.
5. Migrate if needed.
6. Mark running batches as interrupted.
7. Swap the files and start. Synchronization reads what is missing.

The monthly test does all this on a private copy and records the time. Target: at most 24 hours of data lost, and
provisionally 30 minutes to restore.

**These replace the older targets** in [recovery](../backup-and-recovery.md): 1 hour, and 14 daily, 8 weekly and 12 monthly copies.

## Security backlog

| Item | Needed by |
|---|---|
| Storage allowlist instead of a list of known names | **M2.2, before any row is saved** |
| Device identifiers and personal text excluded | **M2.2**, with the allowlist |
| Errors and logs without content on every write path | **M2.2** |
| Database, WAL and copies readable only by the owner. The server sets this already. Other programs must too | **M2.2** |
| Repeated JSON names refused | **M2.2** |
| Changes in Garmin's schema noticed by counting unlisted fields | M2.2 |
| Production database never opened by development | Exists. Keep the test |
| Archive and parser safety | M2.4. Built. The decoder is isolated by the operating system since M2.6 |
| Deadline for a whole run, and a request budget | M2.5. **Built** |
| Saved client object would hold key and token. The worker must never save its workspace | M2.5. **Built:** nothing saves an object, and a test searches the database and every file for invented credentials |
| Encrypted backups, ledger, restore and deletion | M2.6. **Built** |
| Proxy settings from the environment | M2.5. **Built:** they are ignored, with a test |
| R packages not checked for known vulnerabilities | M7 |
| Service account, permissions on the server, key renewal | M7 |
