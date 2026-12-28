# Roadmap

The only roadmap. The owner authorizes each milestone separately. Being listed here is not
permission to start.

| Milestone | Objective | Status |
|---|---|---|
| M0 | Feasibility and architecture | Complete |
| M1.1 | Repository and engineering foundation | Complete |
| M1.2 | Official Garmin integration foundation, with mocked tests | Complete |
| M1.3 | Live Garmin acceptance, by the owner | [Complete](milestones/m1.3-progress.md) |
| M1.3a | Historical dates for the live check | Complete |
| M1.3b | Evidence review and closeout | Complete |
| M2 | Database and ingestion, in six parts below | **M2.1 to M2.3 complete. [M2.4](milestones/m2.4-report.md) complete, waiting for the owner's merge.** M2.5 and M2.6 are not authorized |
| M3 | Core dashboard and visualizations | Not authorized. Substantial work waits for M2 acceptance |
| M4 | Strength, nutrition and body logging | Not authorized |
| M5 | Statistical engine and forecasting | Not authorized |
| M6 | Google Calendar and training plans | Not authorized |
| M7 | Production acceptance, security and deployment | Not authorized |

Mocked Garmin tests never stand in for live acceptance.

## M2

**Gate: no real data is stored before M2.6**, which first needs deletion and tested encrypted backups. The rules
every part must follow are in the [data model](data-model.md#rules-for-m2).

| Part | Scope |
|---|---|
| **M2.1** Database architecture and schema design | Three layers, source identity and revisions, canonical units of observation, time and historical time zones, provenance, missing and invalid data, units, privacy and retention, deduplication and updates, migrations, queries, storage of activity samples. Delivers a proposal, relationships, table specifications, data dictionaries, constraints, decisions and acceptance criteria. **Complete** |
| **M2.2** Raw source persistence | Privacy-filtered records, batches, source identity and revision history, retrieval times, payload hashes, transactions, repeatable ingestion, quarantine of invalid records, reprocessing. **[Complete](milestones/m2.2-report.md), with synthetic data** |
| **M2.3** Canonical normalization | Documented units, time rules, matching of source forms, absent, null, invalid and observed kept apart, lineage, repeatable reprocessing. **[Complete](milestones/m2.3-report.md), with synthetic data** |
| **M2.4** Original files and FIT | [Investigation](integrations/garmin-capabilities.md#original-files-and-fit) of the download, safe bounded retrieval, archive checks, parser choice, samples and laps, GPS and identity controls, retention. **Complete, waiting for the owner's merge:** the [check](milestones/m2.4a-report.md), its [first run](milestones/m2.4b-report.md), and [storage](milestones/m2.4-report.md) with a last run by the owner |
| **M2.5** Synchronization and backfill | Bounded history, incremental and overlapping reads, paging, update detection, retries, deadlines, rate limits, checkpoints, partial and failed batches. An empty answer never deletes stored history |
| **M2.6** Integrity and acceptance | Owner-authorized live ingestion, integrity, duplicates, updates, provenance, backup and restore, query benchmarks, failure recovery, privacy, data quality, inputs for analysis |

### Accepted deferrals

The owner agreed to continue without these. **None of them is verified.**

| Open item | Goes to |
|---|---|
| Real sleep, HRV and weight records, and which fields the devices supply | When suitable data exists |
| Comparison of units, times and both activity forms with real values | M2.6 |
| Original files from other devices and profile versions | When they exist |
| Paging at scale, backfill, incremental reads, update detection | M2.5 |

Details are in [Garmin capabilities](integrations/garmin-capabilities.md).

## Operational and security backlog

| Item | Kind | Handle |
|---|---|---|
| Unknown personal fields pass the filter, which removes known names only | Closed for storage in M2.2 by the [allowlist](database/privacy-and-retention.md#storage-allowlist). Still true in memory | - |
| Device identifiers and a few personal text fields stay in records | Closed for storage in M2.2: the allowlist excludes device identifiers | - |
| Copies made before a migration are not encrypted and never deleted | Nothing real is stored today | M2.6, before the first import |
| No deadline for a whole run. One check could take about 28 minutes at worst | Future requirement | Before M2.5 |
| Up to 42 data requests in one check if everything fails | Known bound | With M2.5's request budget |
| A client object saved to disk would hold the key and token. Confirmed with invented credentials. Nothing saves one | Security limitation | M2.5, the first background worker |
| Proxy settings in the environment may be used by the HTTP library. No test covers this | Unverified behavior | M2.5, before unattended network use |
| R packages are not checked for known vulnerabilities | Missing process | Before production |
| The list of documented field names must be renewed when Garmin changes its document | Maintenance | With each new version of the storage allowlist |
| The check describes only the first element of a list | Known limit | Only if a later check needs it |
| Real rate limits are unknown | Unverified behavior | Stay cautious, never measure by force |
| Settings cannot know about the owner's separate check | Known limit, shown truthfully | With stored synchronization state in M2 |
