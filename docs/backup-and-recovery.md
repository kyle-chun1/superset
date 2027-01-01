# Backup and recovery

For the owner. Every command runs in `backend/`. `Rscript superset_admin.R help` lists all of them. The reasons are in
[decision 11](decisions/0011-real-data-readiness.md).

**Nothing here has been set up on a real computer yet**, and no real data is stored. Tested with synthetic data only.

| Policy | Value |
|---|---|
| Backup | Every 24 hours, so at most 24 hours of data can be lost. Started by hand until a schedule is authorized |
| Kept | 90 days. Never fewer than the last verified and the last restore-tested one |
| Restore test | Monthly |
| Restoration | Within 30 minutes |
| Also | Before each upgrade of a database with real data, and before each stage of live use |

What is overdue is shown by `status`, and in the log at every start of the API.

## Set up, once

1. **Encryption of both volumes**, the one with the database and the one with the backups. The database itself is not encrypted. FileVault
   covers only the internal disk of a Mac. An external one has to be formatted as APFS (Encrypted). A stage is refused if the system
   does not say that both are encrypted.
2. **A separate physical disk.** Another partition or folder of the same disk is refused. If the system cannot tell, the owner has to
   confirm it with `--separate-disk-confirmed`. Use a folder that only you can change, and whose folders above only you or the system can:
   the top folder of an external disk is often open to everybody. macOS can also ignore who owns the files of an external disk, and then the
   disk is refused. Turn off "Ignore ownership on this volume" in Finder under Get Info. FAT and exFAT have no owners and cannot be used.
3. **Two identities**, each made in a folder outside of this repository. Each of them alone opens every backup.

   ```bash
   age-keygen -o superset-identity-1.txt
   ```

   Store the two files in **two different places that do not depend on this computer**, for example a password manager and a
   USB stick in a drawer. Never in this repository, never beside the backups, and **never in a conversation with an agent**.
   If both are lost, every backup is lost.
4. **The public keys** go into one text file, one in a line, as printed by `age-keygen -y FILE`. They are no secret. Both must be of the
   same kind. Newer versions of age can make long keys that start with `age1pq1`. Those need age 1.3 or newer for every restoration.
   Nobody else may read or change the file (`chmod 600`), and its path must have no links.
5. **Settings** in `.env`: `SUPERSET_BACKUP_DIR` and `SUPERSET_BACKUP_RECIPIENTS_FILE`, both absolute paths.
6. `set-up-backups`, which shows the two approved keys: compare them with your identities. Then `backup`, and then one `test-restore` with **each** identity.

A test with each identity is the only proof that the backups can be opened. A backup only says that it was written completely.

## What a backup is

One file, encrypted for both keys, with a small public description beside it. Inside is an ordinary tar archive with a manifest and a
consistent copy of the database, so it opens without superset: `age -d -i IDENTITY FILE | tar -x`. **But then nobody applies later
deletions.** The Garmin key, `.env`, tokens, logs and temporary files are never in it.

While a backup or restoration runs, an unencrypted copy is in a private folder beside the database. The next command removes what
an interrupted one left there.

## Deleting and removing fields

| Command | Effect |
|---|---|
| `delete --list FILE` | Permanently removes observations with all their versions and source records. They cannot come back through synchronization or a restoration |
| `redact` | Removes a field from all history, after the owner has approved a storage policy without it. A value that two fields can have stated goes too, until `garmin_sync.R --revalidate` takes it from the one that is still allowed. Refused while a text of the same kind is damaged |
| `resume` | Finishes one of these after an interruption. Until then no backup and no synchronization begins |
| `purge-deleted` | Removes older backups that can still hold what was deleted, after a newer verified one exists |

Each first prints a preview with a code. Nothing happens until the command is repeated with `--confirm` and that code, which fits only
this scope in this state.

**What deletion promises:** the data is gone from the database file and its journal. Encrypted backups keep it until they expire after at
most 90 days, or until `purge-deleted`. SSDs, snapshots of the file system and Time Machine can keep old blocks, which is why the disk
has to be encrypted. What remains on purpose is the key of the deleted item, for example a date, so that it does not return.

### The deletion ledger

Every deletion is written to an encrypted file on the backup disk **before** anything is deleted. Each of these files is complete and has
a number. **Never remove or copy them by hand.** A restoration refuses to continue if the newest one is missing, damaged or does not
fit to the database.

A small file beside the database, with the ending `.directives`, says what the list of deletions must be. If the three do not agree,
nothing is read from Garmin and no backup is made. So the backup disk has to be connected for every synchronization with Garmin.

If the database is lost, empty or damaged, nobody can say which ledger is the newest. Then `prepare-restore` needs `--ledger RECEIPT`.
**Keep the `ledger_receipt` that each backup and each deletion shows, together with your identities.** It looks like
`3-0123456789abcdef`, and is `0` as long as the only backup is the one from before the first upgrade. If everything here were replaced by
older copies together, only this receipt would show it.

| Code | What to do |
|---|---|
| `ledger_pending` | A change was interrupted. Run `resume` |
| `ledger_unproven` | The small file is missing or damaged. Run `verify-ledger --identity FILE`. It opens the newest ledger and shows its receipt. **Compare it with the one that you kept**, then repeat with `--confirm CODE`. If it is another one, do not confirm |
| `ledger_inconsistent` | The list was changed, or the database or the ledger is an old one. Do not repair it by hand. Move the database away and restore, as below |

**A backup disk that M2.6 has set up** before migration 0007: run `set-up-backups`, then `verify-ledger` in both steps, then `make db-init`.

**A damaged list of deletions.** If rows of the list itself are broken, no new ledger is written, and `resume` and `backup` refuse. Nothing
deleted comes back, but an unfinished deletion cannot be ended either. Keep the damaged database, move it away, and use `prepare-restore`
with the receipt of the newest ledger. Then repeat the deletion that was not finished, because that ledger does not know it. The
same way helps if a whole copy was put in place by hand and holds an unfinished deletion.

Afterwards contact with Garmin stays stopped, as after any lost database. And the file that you moved away still holds what was deleted,
unencrypted: when everything is right, remove it yourself, together with the files that end in `-wal` and `-shm`. No command finds it there.

## Restoring

1. `list-backups`, then `prepare-restore --backup NAME --identity FILE`. The active database is not touched. The copy is checked, upgraded,
   and every deletion and redaction is applied. An unfinished deletion must be ended with `resume` first. A later deletion removes the
   prepared copy. If a field was removed since, a backup with a damaged record is refused, because the field could hide in it.
2. Read the preview. If the old database cannot be read, it shows the two approved keys: compare them with your identities. Then `activate-restore --confirm CODE`. It needs the backup disk, and the application must not run. If anything that
   protects you has changed since the preview, it stops, and step 1 is needed again. The old database stays beside the new one, unencrypted.
3. After an interruption: `continue-restore`. If the new file is not the one that you have confirmed, the old database takes its place again,
   and the command says that the restoration has to be prepared again. Nothing is deleted.
4. When everything is right: `remove-leftovers`.

Counted requests, pauses and refusals are taken over, and no stage authorization survives. **If the old database cannot be read, live
access stays stopped**, because nobody knows whether Garmin demanded a pause. Waiting does not prove that it ended. The owner then uses
`release-recovery --no-provider-pause-confirmed` after at least 24 hours, and only after making sure that no pause is known.

## Checks

| Check | When |
|---|---|
| Quick | Before each backup, and daily with `check-quick` |
| Everything, with `check` | Monthly. Stops after 15 minutes and goes on next time if nothing has changed. Only "complete" counts |

| Finding | What follows |
|---|---|
| One damaged record, recording or interpretation | It is not used. Synchronization reads it again |
| Broken references, returned deleted data, wrong ledger | All writing stops. A lost ledger is written again by `backup`, and `resume` and `redact` still work for what they repair |
| Anything found | `check` ends with status 1 |
| Damaged file | Nothing opens the database |
| Damaged backup | It does not count |

Nothing is repaired or restored by itself, and no hash is recalculated. A suspension ends when `check` completes without the finding, or
with a restoration.

## Changing a key

Put the new public key into the file, then run `rotate-keys --identity FILE --second-identity FILE` with both identities that are valid from
now on. It shows that both open something, and then a preview. With `--confirm CODE` it approves the keys, makes a new ledger and a new
backup, and tests its restoration with both. Until then every command refuses keys that were not approved. Old backups stay as they are, so **keep the old identity until the last backup made with it has expired.** If an identity may be known to
somebody else, replace it at once. Backups they already have stay readable for them.

## Older unencrypted copies

Before M2.6, upgrades left unencrypted copies in `migration-copies/` beside the database. `remove-leftovers` lists and removes them after a
confirmation, if a verified encrypted backup exists. Nothing removes them automatically.

## Development data

Migrations only go forward. A database with real data needs `set-up-backups` before its upgrade, and that works with the older version too. A failed one rolls back completely. One that succeeded but was wrong is undone by restoring the backup from before.
Development databases hold synthetic data and can be deleted and recreated with `make db-init`.
