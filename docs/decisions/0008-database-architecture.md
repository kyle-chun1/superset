# 8. Database architecture

**Status:** The 27 decisions below are approved by the owner (28 planning sessions with Yakul, December 2026). The
**design** that carries them out is proposed in M2.1 and waits for the owner's review.

**Context.** Superset needs a database that keeps fitness data trustworthy for years, can repeat its statistics, and
respects the owner's privacy.

## Approved decisions

| ID | Decision | Designed in |
|---|---|---|
| A1 | Research first: integrity, provenance, reproducibility, privacy, then simplicity. No loss of research information for small savings | [Data model](../data-model.md) |
| A2 | SQLite with WAL, `FULL` synchronization, foreign keys and a 5-second busy timeout, applied to every connection | [Operations](../database/operations-and-recovery.md#connection-settings) |
| A3 | One database with three layers: `raw_`, `core_`, `analytics_` | [Schema](../database/schema.md) |
| A4 | Structured data in SQLite, authorized files in a protected folder with relative path, checksum and provenance | [Schema](../database/schema.md#infrastructure) |
| B1 | Internal integer keys. Provider identifiers separate, as text | [Identity](../database/identity-and-revisions.md#identity) |
| B2 | Explicit deduplication for each domain. Conflicts flagged, equal values never merged | [Identity](../database/identity-and-revisions.md#identity) |
| B3 | Every distinct revision occurrence kept, one current. Unchanged reads add none | [Revisions](../database/identity-and-revisions.md#revisions) |
| B4 | Full provenance, SHA-256 of the filtered payload, versioned filter and serializer | [Hashing](../database/identity-and-revisions.md#hashing) |
| C1 | Typed tables for each domain with a clear unit of observation. No generic metric table | [Schema](../database/schema.md#table-properties) |
| C2 | Shared activity table with extensions by sport. Running first | [Activities](../database/schema.md#canonical-activities) |
| C3 | Samples and laps at native resolution, original order and times. No smoothing on import | [Activities](../database/schema.md#canonical-activities) |
| C4 | Separate tables for daily health, sleep and HRV. No readiness score | [Health](../database/schema.md#canonical-health) |
| C5 | Strength in four tables: sessions, exercises, sets, library | [Strength](../database/schema.md#canonical-strength-m4) |
| C6 | Food library, consumption with nutrition snapshot, separate body measurement events. Daily totals derived | [Nutrition](../database/schema.md#canonical-nutrition-m4) |
| C7 | Plans and completed training separate, with optional links | [Planning](../database/schema.md#canonical-planning-m6) |
| D1 | UTC, historical zone, original local time and local date. Uncertainty explicit | [Time](../data-model.md#time) |
| D2 | Metric canonical units. Source values stay raw. No unit assumed | [Units](../data-model.md#units) |
| D3 | Versioned, machine-readable measurement dictionary | [Dictionary](../database/measurement-dictionary.md) |
| D4 | `NULL` for missing, with sparse status. Zero stays zero. No imputation outside analysis | [Missing values](../database/measurement-dictionary.md#missing-values) |
| D5 | Quarantine by field, or by record when identity or structure fails. Outliers are not invalid | [Quarantine](../database/measurement-dictionary.md#quarantine) |
| D6 | Cheap results on demand, expensive ones saved with provenance. Marked stale, not overwritten | [Analytical runs](../database/identity-and-revisions.md#analytical-runs) |
| E1 | Full-path storage allowlist before hashing, saving, quarantine and diagnostics | [Allowlist](../database/privacy-and-retention.md#storage-allowlist) |
| E2 | Original FIT files deleted after processing | [FIT](../database/privacy-and-retention.md#original-files-and-fit) |
| E3 | Data kept indefinitely with owner-controlled deletion. Logs 30 days, backups 90 | [Deletion](../database/privacy-and-retention.md#deletion) |
| F1 | Indexes for real queries. Target: 20 million samples, ordinary queries under 100 ms | [Performance](../database/acceptance.md#performance) |
| F2 | Short serialized writes, concurrent readers, no network or heavy work in a write | [Writing](../database/operations-and-recovery.md#writing-and-reading) |
| F3 | Sequential migrations, verified copy before each, daily encrypted backups on another disk, monthly restore test. 24 hours and provisionally 30 minutes | [Backup](../database/operations-and-recovery.md#backup) |
| **G1** | Consolidation of all of these into a design. **Approval to consolidate, not to build** | M2.1 |

**When rules conflict**, this order decides: legal and provider limits, privacy and deletion, correctness,
reproducibility, durability, simplicity, performance.

## Main proposals of the design

- A parent table, `core_observations`, so that lineage, statuses and statistics use real foreign keys.
- A snapshot of each interpretation, so that a statistical run can always show its exact inputs.
- Text identity keys with a stated basis, the same ones used to prevent the return of deleted items.
- One row for each combination of rule versions.
- A deletion ledger outside the database, applied at every restore.

**Consequences.** More tables than a simple tracker needs, and a snapshot repeats current values. In return, results can be
explained years later. What remains open is in [open decisions](../database/open-decisions.md).
