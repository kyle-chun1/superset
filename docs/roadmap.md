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
| M2 | Database and ingestion, in six parts below | **M2.1 to [M2.5](milestones/m2.5-report.md) complete, with synthetic data.** The findings of an [outside audit](milestones/duet-audit-reconciliation.md) were checked before M2.6. **M2.6 is in progress:** the part without real data is built, and [hardened](milestones/m2.6-security-hardening-report.md) after a review. Live stages need the owner one by one |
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
| **M2.4** Original files and FIT | [Investigation](integrations/garmin-capabilities.md#original-files-and-fit) of the download, safe bounded retrieval, archive checks, parser choice, samples and laps, GPS and identity controls, retention. **Complete:** the [check](milestones/m2.4a-report.md), its [first run](milestones/m2.4b-report.md), and [storage](milestones/m2.4-report.md) with a last run by the owner |
| **M2.5** Synchronization and backfill | [One queue](integrations/synchronization.md) for history, recent days and later checks, with limits, retries, deadlines, coverage by day, identity checks of files and recovery after a crash. An empty answer never deletes anything. **[Complete](milestones/m2.5-report.md), with synthetic data. Contacting Garmin is refused in the code** |
| **M2.6** Integrity and acceptance. **In progress** | [Backup, restoration, deletion, checks](backup-and-recovery.md) and [live stages](integrations/synchronization.md#stages-of-the-first-live-use) are built, [reviewed](milestones/m2.6-pre-ingestion-report.md) and [measured with ten years of data](milestones/m2.6-benchmark-report.md), all synthetic. Still to come: the live stages that the owner authorizes one by one, and what they show about duplicates, updates, units, data quality and recovery with real data |

### Accepted deferrals

The owner agreed to continue without these. **None of them is verified.**

| Open item | Goes to |
|---|---|
| Real sleep, HRV and weight records, and which fields the devices supply | When suitable data exists |
| Comparison of units, times and both activity forms with real values | M2.6 |
| Original files from other devices and profile versions | When they exist |
| Paging at scale, backfill, incremental reads, update detection. Built and tested with synthetic data in M2.5 | M2.6 |

Details are in [Garmin capabilities](integrations/garmin-capabilities.md).

## Operational and security backlog

| Item | Kind | Handle |
|---|---|---|
| Unknown personal fields pass the filter, which removes known names only | Closed for storage in M2.2 by the [allowlist](database/privacy-and-retention.md#storage-allowlist). Still true in memory | - |
| Device identifiers and a few personal text fields stay in records | Closed for storage in M2.2: the allowlist excludes device identifiers | - |
| Copies made before a migration were not encrypted | Closed in M2.6: real data needs an encrypted backup first | - |
| The owner's check of M1.3 has no deadline for a whole run and no budget: about 28 minutes and 42 data requests at worst. Synchronization has both | Known bound | Only if the check is used again |
| A client object saved to disk would hold the key and token. Confirmed with invented credentials. Nothing saves one | Closed in M2.5 for synchronization, with a test | - |
| Proxy settings in the environment may be used by the HTTP library | Closed in M2.5: ignored, with a test | - |
| The API does not check the `Host` header, so a website could reach it through a name that points to this computer. Today it only answers with states, counts and dates of runs | Audit F06. Closed in M2.6: fixed hosts and origins only | - |
| The text of an unexpected error is written to the server log. No handler touches personal values today | Audit Q05. Closed in M2.6 with fixed texts | - |
| An activity of a type the dictionary does not know, such as `treadmill_running`, is stored without its running values, and nothing counts it | Audit F03 | M2.6 with real types, and shown beside every running total in M3 |
| The example chart puts every day at the same distance, so days that are left out of the data would not show as a gap. The example names each missing day. Its labels have no year | Audit F07 | M3, before a chart shows real data |
| The time zone tables that normalization used are not recorded | Audit F04, [OD-35](database/open-decisions.md#od-35). Closed in M2.6 | - |
| Only the code keeps history from being changed, not the database | Audit F05, [OD-36](database/open-decisions.md#od-36). Closed in M2.6 | - |
| R packages are not checked for known vulnerabilities | Missing process | Before production |
| The list of documented field names must be renewed when Garmin changes its document | Maintenance | With each new version of the storage allowlist |
| The check describes only the first element of a list | Known limit | Only if a later check needs it |
| `garmin_check.R` and `garmin_fit_check.R` were separate ways to contact Garmin, outside of stages | Switched off in M2.6 | Remove them, or send them through the stages, when nobody needs them |
| Programs that run as the owner can read the database and the local key | Known limit, [decision 12](decisions/0012-security-hardening.md) | A separate account on the server |
| Releasing the suppression of a deleted item | Not built | When needed |
| Real rate limits are unknown | Unverified behavior | Stay cautious, never measure by force |
| Settings cannot know about the owner's separate check | Known limit, shown truthfully | - |
| Two copies of one database have separate limits and ownership | Known limit | Before a second computer is used |
| A time change while the computer is off cannot be noticed | Known limit of the request limits | - |
