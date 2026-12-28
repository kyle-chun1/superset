# Acceptance plan

Part of the [database design](../data-model.md). Nothing here authorizes work.

## Ready for M2.2?

**Built.** See the reports of [M2.2](../milestones/m2.2-report.md), [M2.3](../milestones/m2.3-report.md) and [M2.4](../milestones/m2.4-report.md). This was the
boundary proposed in M2.1.

| Part | Content |
|---|---|
| Migration `0002` | `meta_sources`, `meta_pipeline_versions`, `meta_ingestion_batches`, `meta_deletions`, `meta_deletion_suppressions`, `raw_records`, `raw_record_revisions`, `raw_retrievals`, `raw_validations`, `raw_validation_issues` |
| Identity | Keys from the [identity table](identity-and-revisions.md#identity), conflicts to quarantine |
| Revisions | A, A, B, A gives three. Late arrivals. Cause of change |
| Serializer and hash | `superset-json/1`, SHA-256, `openssl` declared directly |
| Privacy | Storage allowlist, version 1, for the six operations. Unlisted fields counted |
| Validation | Outcome and fixed codes for each revision. Reprocessing |
| Transactions | One page at a time, batch states, one running batch |
| Suppression | Checked before saving. Rows are only made by tests, because deletion itself is M2.6 |
| Migration safety | Verified copy before an upgrade, integrity check after |
| Fixtures | Synthetic only, for each case below |
| Documentation | Data model, changelog, decision |

**Out of scope:** canonical tables, dictionary beyond what validation needs, FIT, synchronization, backfill, scheduling,
API routes, interface, deletion procedure, encrypted backup, **and any real data**.

**When may real data be stored?** The first authorized real import is in M2.6. Before it, these must exist:
allowlist, deletion with suppression, encrypted backup with a tested restore, and the ledger. If the owner
wants to store real data earlier, those parts must move forward with it.

### Milestones

| Part | Builds | Tables |
|---|---|---|
| M2.2 | Above | 10 |
| M2.3 | Dictionary, normalization, versions, lineage, statuses | `meta_metrics`, shared `core_` tables, activities, running, health, sleep, HRV, body |
| M2.4 | Files, samples, laps | `raw_sample_blocks`, `core_activity_recordings`, samples, laps |
| M2.5 | Synchronization | Six `sync_` tables, `core_recording_checks` |
| M2.6 | Deletion, backup, restore, benchmarks, authorized import | None expected |
| M4, M5, M6 | Manual logging, analysis, plans | Their own |

Sleep, HRV and body tables may wait for real records even within M2.3.

## Tests

All use synthetic data. "Real" marks what also needs an owner-authorized check.

| Area | Must show | Part |
|---|---|---|
| Identity | Stable lookup, same identifier in two sources stays two, identifiers above 2^53 exact, missing and conflicting identity quarantined. **Real:** OD-23, OD-24 | M2.2 |
| Revisions | First, repeat, change, reversion, late arrival, change of policy only, change of both | M2.2 |
| Serializer | Key order irrelevant, array order kept, null and absent differ, `5` equals `5.0`, 17-digit numbers, large integers, negative zero, infinity refused, repeated names, fixed expected hashes. **Same hashes on macOS and Linux** | M2.2 |
| Privacy | Unknown fields at every depth, unlisted child of a listed parent, device identifiers, coordinates, wrong type in a listed field. Marker values searched for in the database, WAL file, logs, errors and quarantine | M2.2 |
| Transactions | All or nothing, process killed in the middle, duplicate retry, readers during a write, two writers, second batch refused | M2.2 |
| Batches | Every state, empty answer deletes nothing, counts match rows | M2.2 |
| Constraints | Each `CHECK` and foreign key refuses a bad row, `NaN` refused in code | Each |
| Normalization | Each conversion against an independent calculation, unresolved units have no value, zero stays zero, each missing status, partial records, list and detail, rebuild gives the same result. **Real:** OD-26, OD-27 | M2.3 |
| Time | Travel, both changes of daylight saving, ambiguous hour, no zone, offset and zone disagree, date only, sleep over midnight | M2.3 |
| Files | Oversized, bomb, unsafe names, links, damaged, crash and cleanup, no coordinates or devices afterwards, equal times, gaps. **Real:** OD-30 | M2.4 |
| Synchronization | Resume, overlap, coverage never ahead of saved data, deadline, budget, killed processes. **[Tested](../milestones/m2.5-report.md) with synthetic data. Real:** OD-32 | M2.5 |
| Deletion | Every table, dependent runs, suppression, crash at each step, bytes of a marker gone from the file | M2.6 |
| Recovery | Restore, wrong key, damaged and incomplete backup, ledger newer than the backup, missing ledger, failed migration, recovery key drill | M2.6 |
| Analysis | Runs become stale, exact inputs after a change, invalidated after deletion | M5 |

## Performance

Approved: ten years of synthetic data, 20 million samples, ordinary indexed queries under 100 ms. **This has not been
measured, and the section is a method.** M2.4 measured [single recordings](../milestones/m2.4-report.md#performance) of up to
10,000 samples.

**Where.** The Ubuntu server decides acceptance. The owner's Mac is not used for the full test without asking.

**Data.** A script with a fixed seed: 4,000 activities averaging 5,000 samples, from 600 to 40,000. Mostly one second apart,
with 10% uneven and gaps. Heart rate missing in 2%, power in 40% of activities. 3,650 daily rows with 5% missing days, two
revisions for each recent record, 50,000 sets and food entries. It is built in steps, only with 10 GB free, in a
temporary folder, and never kept in Git.

**Expected size, estimate:** in synthetic recordings one sample took about 50 bytes as a row and 16 to 20 bytes in its block. For
20 million that is about 1 GB, plus 0.3 to 0.4 GB of raw blocks.

**Record:** hardware, disk, R, RSQLite and SQLite versions, database and index size, cache setting, commit, seed.

| Measurement | Method | Proposed limit |
|---|---|---|
| Ordinary query, warm | 200 repetitions with different parameters, after 20 to warm up | **p95 under 100 ms**. Median and p99 reported |
| Ordinary query, cold | New process, file cache cleared where allowed, 20 repetitions | Reported |
| Same, while importing | One writer saving pages | p95 under 200 ms |
| Waiting time of a manual entry during an import | 50 entries | p95 under 1 s |
| Activity with 100,000 samples | Read whole | Under 1 s |
| Import of one activity with 5,000 samples | One transaction | Under 1 s |
| Backup, verified and encrypted | Whole database | Under 10 min |
| Restore, with checks and ledger | Whole database | Under 30 min |
| Peak memory of the API | During all queries | Under 500 MB |

Only the first limit has an approved number. The percentile and the others are proposals. Times are measured
in R, from sending the query to having the data frame. If a query is too slow, first read its plan, then add an index, and
only then consider anything stored.
