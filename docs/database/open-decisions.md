# Open decisions

What the 27 approved decisions leave open. None of them is reopened here. Part of the
[database design](../data-model.md).

**"Policy"** needs the owner. **"Technical"** is an implementation choice that comes with the design's
approval. **"Evidence"** waits for real data.

## For the owner

### OD-01

**Decided. What may be stored: the field list, version 1.** The owner approved the proposal below as it stands, in
December 2026.

- **Why:** everything not listed is lost unless it is read again. Everything listed is kept indefinitely.
- **Proposal:** the [195 paths](privacy-and-retention.md#fields-version-1). Left out, among others: split summaries, blood oxygen and hydration by day, sleep notes, Body Battery events.
- **Alternatives not taken:** a shorter list of only what M3 needs, or adding split summaries.
- **Risk:** too short means reading history again. Too long keeps data without a use.

### OD-02

**Decided and built in M2.6.** Deleted data in backups: the proposal below.

- **Why:** 90 days of backups and immediate permanent deletion [cannot both hold](privacy-and-retention.md#backups-and-deletion-owner).
- **Proposal:** normally let backups expire, never restore deleted items, and offer "purge now", which destroys older backups.
- **Alternatives:** always purge, or rewrite every backup.
- **Risk:** expiry leaves an encrypted copy for up to 90 days. Purging loses recovery points.

### OD-03

**Decided. The trace that prevents re-import.** The owner approved the proposal below in December 2026.

- **Why:** without a trace, deleted items return at the next synchronization.
- **Proposal:** a [plain identity key](privacy-and-retention.md#preventing-re-import) until the owner removes it.
- **Alternatives not taken:** a keyed hash, or no trace and a warning.
- **Risk:** the plain key shows that something was deleted on a date. A lost secret would bring data back.

### OD-04

**Decided and built in M2.6.** Removing a field from history when the policy becomes stricter: the proposal below. No field is authorized for removal now.

- **Why:** it alters revision history, which is otherwise permanent.
- **Proposal:** [redact](privacy-and-retention.md#removing-a-field) stored copies, with the owner's confirmation each time.
- **Alternative:** apply only to new data.
- **Risk:** older results can no longer be reproduced, or a field stays that the policy forbids.

### OD-05

**Decided and built in M2.6.** Backup encryption, keys and place: `age` with two keys of the owner, **none of them on the computer**, and a separate
physical disk. The owner still has to name the disk and make the keys.

- **Why:** a lost key loses every backup. The second disk must be the owner's choice.
- **Proposal:** [`age` with two keys](operations-and-recovery.md#keys-owner), and a second physical disk that the owner names.
- **Alternatives:** restic, or a single key held only by the owner, which ends automatic checking of encrypted copies.
- **Needs:** knowledge of the server's disks.

### OD-06

**Decided. When Garmin's two forms of one activity disagree.** The owner approved this policy in December 2026, with the
authorization of M2.3.

- **Why:** taking the latest or the detail silently could be wrong.
- **Policy:** only measurements with the same meaning are compared, after conversion. If they agree, the value is stored. If one is
  absent, null or invalid, the valid one is used. If two valid values differ, the value is `NULL`, marked `unresolved`, and both
  stay in the raw layer. A later revision that resolves it makes a new version, and the unresolved one stays in history.
- **Never:** a silent preference for the detail or the latest, an average, or a tolerance chosen for a provider.
- **As built:** values must be exactly equal after conversion. Both forms use the same units and conversions, so no tolerance was needed.
- **Later:** synchronization reads the detail again when the list has changed (M2.5). How often real records disagree is still open (OD-26).
- **Alternative not taken:** use the detail and mark it. Fewer gaps, but a doubtful value could enter statistics.

### OD-07

**Decided. Decoded samples are kept twice.** The owner approved the proposal below in the M2.4 specification, December 2026.
**Which fields: decided** on December 27, 2026, [44 fields, version 1](fit-recordings.md). Built in M2.4c.

- **Why:** the original file is deleted, so canonical rows alone could not be corrected if a unit was wrong.
- **Proposal:** a compressed filtered copy in the raw layer beside the rows. Estimated at 20% more space. Measured with the approved fields: 31 to 41% more.
- **Alternative:** rows only. Simpler, but a normalization error could be permanent.

### OD-08

**Manual entries without a raw copy.** Architecture. Before M4.

- **Why:** the approved flow goes from raw to canonical. For something typed into Superset, a raw copy would repeat the entry.
- **Proposal:** their full history is in `core_observation_versions`, and the raw layer is for outside sources.
- **Alternative:** a raw record for each entry. Uniform, but doubles the write path.

### OD-33

**Decided and built in M2.6.** How often to synchronize: **every 6 hours**, four times a day, with lower limits for the first live use. Nothing is scheduled yet.

- **Why:** the plan was every 60 minutes. The approved 8 access tokens in 24 hours allow 8 executions with requests.
- **Proposal:** every 4 hours, which leaves two for the owner's own use.
- **Alternative:** more tokens a day. The token itself is never stored.

### OD-34

**Direction decided in M2.6:** both forms are kept apart, and the rule stays as it is until there is evidence of real edits.
An activity shortened in Garmin Connect.

- **Why:** its original file is longer than the activity, so the [approved rule](../integrations/synchronization.md#does-a-file-belong-to-its-activity) quarantines it.
- **Proposal:** look at real cases first. Then perhaps a reviewed release of one file, with a record of who decided and why.
- **Risk:** a release that is too easy would let a wrong file into statistics.

### OD-35

**Decided and built in M2.6.** Which time zone tables were used: version and a fingerprint are recorded, and changes are shown. From the audit of December 2026 (F04).

- **Why:** local times are checked and converted with the tables of this R installation. After an update, the same source could give another
  result, and nothing would say why.
- **Proposal:** record the version, `attr(OlsonNames(), "Version")`, with the rules of each interpretation, in a new migration.
- **Alternative:** note it in the backup and restore procedure only.

### OD-36

**Decided and built in M2.6.** Protecting history in the database itself, with triggers. From the audit (F05).

- **Why:** the application only adds revisions, but any program that opens the file can change one. The [hash](identity-and-revisions.md#hashing)
  notices a changed payload and nothing else.
- **Proposal:** triggers that refuse to change finished revisions and versions, with one deliberate way for deletion and redaction. They can
  only be written once OD-02 and OD-04 are decided.
- **Alternative:** leave it to the code and to backups.

### Meanings for M3 and later

Proposals of the same audit. **None is approved or built.** Each needs the owner before the first number that depends on it.

| ID | Proposal | Needed for |
|---|---|---|
| D-01 | Weeks start on Monday, by the stored local date | M3 |
| D-02 | Pace from moving time. Pace from elapsed time has its own name | M3 |
| D-03 | Splits are interpolated between samples, and refused if distance runs backwards | M3 |
| D-04 | Warm-up sets do not count in volume | M4 |
| D-05 | A set done on each side counts twice | M4 |
| D-06 | Estimated one-rep max by Epley, for 1 to 10 repetitions. One repetition is the measurement itself | M4 |
| D-07 | Weight trend: weighted by age, half after 7 days, 42 days, at least 5 weigh-ins, none if the last is two weeks old | M3 |
| D-08 | Averages of food use only days logged in full, at least 4 of 7 | M4 |
| D-09 | Forecast: a straight line through 42 days with a prediction interval, always beside "repeat the last value" | M5 |
| D-10 | A plan entry matches one session of the same kind within one day | M6 |

## Technical, approved with the design

| ID | Question | Proposal | Alternative and risk | Milestone |
|---|---|---|---|---|
| OD-09 | Instants | Text, whole seconds, with `Z`. Exact, readable, sorts correctly, matches existing tables | Integer milliseconds are smaller, but RSQLite returns them as `integer64`, which R and JSON handle badly. Mixing whole and fractional seconds in text sorts wrongly, so fractions stay raw | M2.2 |
| OD-10 | Sample times | Integer milliseconds from a stated base | Text would add about 20 bytes to 20 million rows | M2.4 |
| OD-11 | Source names | Local names, no account identifier | An account hash would detect a changed account, but stores identity | M2.2 |
| OD-12 | Revisions | Occurrences with inline payload. Moving pointer | Separate content table saves little | M2.2 |
| OD-13 | Serializer | Own restricted one, 1 version | A JavaScript engine for RFC 8785 is a heavy dependency. `jsonlite` loses digits | M2.2 |
| OD-14 | Rules used | One row for each combination of versions | Five columns on every row | M2.2 |
| OD-15 | Lineage | Record level, exceptions by field | Field level for all: millions of rows without a use | M2.3 |
| OD-16 | References to any observation | A parent table with real foreign keys | Table name and number, which SQLite cannot check | M2.3 |
| OD-17 | Exact inputs of statistics | Snapshot of each version | Rerunning old code, which may no longer run | M2.3 |
| OD-18 | Definition files | JSON, one folder for each version | YAML adds a dependency | M2.2, M2.3 |
| OD-19 | Unknown fields | Count only. The owner's check shows documented names | Saving names could save private text | M2.2 |
| OD-20 | Ordinary absence | `NULL` without a row | A row for each absent field hides the exceptions | M2.3 |
| OD-21 | Names of existing tables | Keep them | Renaming for uniformity risks the migration history | M2.2 |
| OD-22 | Performance measure | p95 of warm queries, 200 repetitions. **Used in M2.6**, [all targets met](../milestones/m2.6-benchmark-report.md) | Median hides slow cases | M2.6 |

## Waiting for evidence

| ID | Question | Why it matters | Evidence needed | Milestone |
|---|---|---|---|---|
| OD-23 | Is `activityId` stable after an edit? | Otherwise duplicates | Owner edits an activity and reads it before and after. Synchronization handles both answers | M2.6 |
| OD-24 | Does the daily `uuid` change on recalculation? | Could become a better key | Two reads of a recent day. It is not used as a key | M2.6 |
| OD-25 | Does every change move `lastUpdateDate`? | Finding changes cheaply | Same as OD-23. Until then the detail is also read again after 90 days | M2.6 |
| OD-26 | Do list and detail agree, and how closely? | Precedence and tolerance | Real pairs. The rule is built (OD-06), and only synthetic pairs were tested | M2.6 |
| OD-27 | Units: daily energy, respiration, HRV, VO₂ max, training load, vertical ratio, body composition | No canonical column until settled | Comparison with Garmin's display by the owner, or official text. M2.3 left all of them without a column | M2.6 |
| OD-28 | Sleep: time format, dates, naps, whether stages add up | Table may change | One real record | When available |
| OD-29 | HRV and weight: identity, method, measured or typed | Same | One real record of each | When available |
| OD-30 | Original file: format, size, units, laps, sample times | All of M2.4 | **Mostly answered** by files of the owner ([first run](../milestones/m2.4b-report.md), [last run](../milestones/m2.4-report.md#the-last-check)). Open: units against Garmin's display (M2.6), and other devices | M2.4 |
| OD-31 | FIT parser: options, license, safety, profile version | Trust in samples | **Decided:** `fit-file-parser` 7.2.0, [decision 9](../decisions/0009-fit-decoder.md) | M2.4 |
| OD-32 | Largest page, retention at Garmin, rate limits | Backfill and budget | No official number was found. Careful authorized reads, within the owner's [limits](../integrations/synchronization.md#limits) | M2.6 |
| OD-37 | Do stress values of -1 or -2 mean "not measured"? | They are stored as `invalid` today, which reads like an error | One real answer (audit Q01) | M2.6 |
| OD-38 | What does a REM time of zero mean if the device does not say whether it detects REM? | It counts as measured today. Only an explicit "no" changes that | One real record, then the owner decides (audit Q02) | When available |

**Real data is needed to settle most of these.** M2.3 was built and tested with synthetic records, and
its units and precedence stay `documented`, not `verified`, until the owner authorizes a comparison.

## Tensions between approved rules

| Rules | Tension | Handling |
|---|---|---|
| E3 deletion, F3 backups | A backup outlives a deletion | **OD-02** |
| E3 deletion, E1 privacy | Preventing re-import needs a trace | Plain trace, approved in **OD-03** |
| B3 full history, E1 stricter policy | Old revisions may hold a field no longer allowed | **OD-04** |
| F3 encryption with separate keys, F3 automatic checks | Checking needs a key | Two keys, **OD-05** |
| D5 keep the source, E1 allowlist | A value of the wrong type could hold anything | Privacy first: not stored, only the issue |
| E2 delete files, B3 reprocessing | A better parser needs the file again | Accepted by E2. Stated in the design |
| A3 raw to canonical, manual entries | No outside source | **OD-08** |

None of them blocks the design. All are decided but OD-08.
