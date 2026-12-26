# Backup and recovery

**No backup system exists yet.** These are the approved targets.

| Policy | Target |
|---|---|
| Recovery point | 24 hours |
| Recovery time | 1 hour |
| Retention | 14 daily, 8 weekly, 12 monthly |

Backups must be consistent SQLite snapshots (the online backup API or `VACUUM INTO`),
include related files, be encrypted, and have a verified second destination. Copying a live
`.sqlite` file on its own is not a backup, because recent writes may still be in its `-wal`
file.

## Migrations

Migrations only go forward. A failed one rolls back completely and is not recorded, so it is
safe to correct and rerun. One that succeeded but was wrong is undone by restoring the backup
taken before it, not by a reverse migration. Always back up before migrating real data.

## Development data

Development databases hold synthetic data and can be deleted and recreated with
`make db-init`.
