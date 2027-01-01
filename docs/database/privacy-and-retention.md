# Privacy, retention and deletion

Part of the [database design](../data-model.md). Items marked **Owner** need a decision, listed in
[open decisions](open-decisions.md).

## Order of processing

```
answer in memory ─> safe parsing ─> storage allowlist ─> serialize ─> hash ─> validate
  ─> suppression check ─> save raw ─> normalize ─> analysis
```

Being allowed to **process** something is not being allowed to **keep** it. An unfiltered answer exists only in
memory, for one page, and never reaches the database, quarantine, logs, errors or temporary files. The
suppression check needs only the identity key and happens before anything is saved.

**Failure paths.** Between the answer and the allowlist, code signals errors only with fixed text, as
`garmin_abort()` does today. R tracebacks, `print()` of a record and crash dumps count as output.

## Storage allowlist

The adapter's present filter removes names it knows and lets everything else pass. That is acceptable in
memory and **not** for storage. Storage uses a second, stricter filter:

- One list for each operation, with full paths. Allowing `summaryDTO` allows nothing inside it.
- Each path has a type, a reason and the policy version. A list of objects is written `name[].field`, and each
  element is filtered.
- Anything not listed is dropped, including new fields from Garmin. Only their **number** is recorded, never their
  names, because a name can itself be private.
- A value of the wrong type is dropped, and the path and a code are recorded. Two details: a number written as text is
  kept, because it can be repaired, and a date or time field keeps a wrong date, but no words or other numbers.
- To find out about new fields, the owner can run the live check, which prints documented names only.
- The present filter stays as a second barrier.

### Fields, version 1

**Approved by the owner, December 2026 (OD-01).** This approves the list and not storage itself, which needs an
authorized import. The machine-readable form is `backend/definitions/storage-policy/1/`, and a test compares both. A field can be added or removed only with the owner's approval and a new version.

Every path below was checked against Garmin's OpenAPI document 1.0.0. Being listed means "may be kept as
Garmin sent it". It does not mean its unit is settled.

`activity_list`

```paths SummarizedActivityDTO
activityId id
activityName text
description text
activityType.typeKey text
activityType.typeId id
activityType.parentTypeId id
startTimeGMT text
startTimeLocal text
endTimeGMT text
beginTimestamp number
distance number
duration number
movingDuration number
elapsedDuration number
elevationGain number
elevationLoss number
avgElevation number
minElevation number
maxElevation number
averageSpeed number
maxSpeed number
avgGradeAdjustedSpeed number
averageHR number
maxHR number
hrTimeInZone_1 number
hrTimeInZone_2 number
hrTimeInZone_3 number
hrTimeInZone_4 number
hrTimeInZone_5 number
averageRunningCadenceInStepsPerMinute number
maxRunningCadenceInStepsPerMinute number
avgStrideLength number
avgGroundContactTime number
avgVerticalOscillation number
avgVerticalRatio number
avgPower number
maxPower number
normPower number
powerTimeInZone_1 number
powerTimeInZone_2 number
powerTimeInZone_3 number
powerTimeInZone_4 number
powerTimeInZone_5 number
calories number
bmrCalories number
vO2MaxValue number
activityTrainingLoad number
aerobicTrainingEffect number
anaerobicTrainingEffect number
moderateIntensityMinutes number
vigorousIntensityMinutes number
steps number
lapCount number
fastestSplit_1000 number
fastestSplit_1609 number
fastestSplit_5000 number
fastestSplit_10000 number
fastestSplit_21098 number
manufacturer text
```

`activity_detail`

```paths ActivitySummaryDTO
activityId id
activityName text
description text
activityTypeDTO.typeKey text
activityTypeDTO.typeId id
activityTypeDTO.parentTypeId id
eventTypeDTO.typeKey text
timeZoneUnitDTO.timeZone text
summaryDTO.startTimeGMT text
summaryDTO.startTimeLocal text
summaryDTO.distance number
summaryDTO.duration number
summaryDTO.movingDuration number
summaryDTO.elapsedDuration number
summaryDTO.elevationGain number
summaryDTO.elevationLoss number
summaryDTO.avgElevation number
summaryDTO.minElevation number
summaryDTO.maxElevation number
summaryDTO.averageSpeed number
summaryDTO.averageMovingSpeed number
summaryDTO.maxSpeed number
summaryDTO.avgGradeAdjustedSpeed number
summaryDTO.averageHR number
summaryDTO.minHR number
summaryDTO.maxHR number
summaryDTO.averageRunCadence number
summaryDTO.maxRunCadence number
summaryDTO.strideLength number
summaryDTO.groundContactTime number
summaryDTO.verticalOscillation number
summaryDTO.verticalRatio number
summaryDTO.averagePower number
summaryDTO.minPower number
summaryDTO.maxPower number
summaryDTO.normalizedPower number
summaryDTO.calories number
summaryDTO.bmrCalories number
summaryDTO.activityTrainingLoad number
summaryDTO.trainingEffect number
summaryDTO.anaerobicTrainingEffect number
summaryDTO.moderateIntensityMinutes number
summaryDTO.vigorousIntensityMinutes number
summaryDTO.steps number
metadataDTO.lapCount number
metadataDTO.lastUpdateDate text
metadataDTO.uploadedDate text
metadataDTO.isOriginal boolean
metadataDTO.trimmed boolean
metadataDTO.manualActivity boolean
metadataDTO.elevationCorrected boolean
metadataDTO.autoCalcCalories boolean
metadataDTO.manufacturer text
metadataDTO.fileFormat.formatKey text
```

`daily_summary`

```paths UserDailySummaryV2DTO
uuid text
calendarDate text
source text
includesWellnessData boolean
includesActivityData boolean
wellnessChronology.startTimestampGmt text
wellnessChronology.startTimestampLocal text
wellnessChronology.endTimestampGmt text
wellnessChronology.endTimestampLocal text
wellnessChronology.totalDurationInMillis number
movement.steps.value number
movement.steps.distanceInMeters number
movement.steps.goal number
movement.floorsAscended.value number
movement.floorsAscended.distanceInMeters number
movement.floorsDescended.value number
movement.floorsDescended.distanceInMeters number
heartRate.minValue number
heartRate.maxValue number
heartRate.restingValue number
calories.burnedTotal number
calories.burnedActive number
calories.burnedResting number
intensityMinutes.moderate number
intensityMinutes.vigorous number
intensityMinutes.goal number
stress.avgLevel number
stress.maxLevel number
stress.totalDurationInMillis number
stress.restDurationInMillis number
stress.activityDurationInMillis number
stress.uncategorizedDurationInMillis number
stress.lowStressDurationInMillis number
stress.mediumStressDurationInMillis number
stress.highStressDurationInMillis number
bodyBattery.minValue number
bodyBattery.maxValue number
bodyBattery.chargedValue number
bodyBattery.drainedValue number
bodyBattery.featureVersion text
respiration.avgValue number
respiration.minValue number
respiration.maxValue number
respiration.algorithmVersion number
```

`sleep_daily`, provisional until a real record is seen

```paths DailySleepDTO
id id
calendarDate text
sleepTimeSeconds number
napTimeSeconds number
deepSleepSeconds number
lightSleepSeconds number
remSleepSeconds number
awakeSleepSeconds number
unmeasurableSleepSeconds number
awakeCount number
sleepStartTimestampGMT text-or-number
sleepEndTimestampGMT text-or-number
sleepStartTimestampLocal text-or-number
sleepEndTimestampLocal text-or-number
sleepWindowConfirmationType text
deviceRemCapable boolean
sleepFromDevice boolean
avgHeartRate number
averageRespirationValue number
averageSpO2Value number
sleepVersion number
```

`hrv_daily`, provisional

```paths HrvSummaryDTO
calendarDate text
lastNightAvg number
lastNight5MinHigh number
weeklyAvg number
baseline.lowUpper number
baseline.balancedLow number
baseline.balancedUpper number
status text
createTimeStamp text
```

`weight`, provisional

```paths DateWeightDTO
calendarDate text
timestampGMT number
weight number
bmi number
bodyFat number
bodyWater number
boneMass number
muscleMass number
```

### Left out on purpose

| Field | Reason |
|---|---|
| Coordinates, place names, polylines | GPS is off by default |
| Owner profile, names, images, `userProfile…` | Not needed |
| Comments, likes, conversations | Social, and about other people |
| `bodyBattery.activityEvents[]`, including `deviceId` | Device identifier. The events have no approved use |
| `metadataDTO.sensors[]`, including `serialNumber` | Device identifier |
| `activityUUID` | A second identifier without a use |
| `userNote`, `kidSleepNote`, `diveInfo`, `jetLag`, `ageGroup` | Unneeded personal text or detail |
| Garmin's advice and message texts | Not observations |
| Split summaries | Not laps, meaning partly open, no approved use. **They can be read again later if wanted** |
| Hydration, blood oxygen by day | Outside the present scope |
| `sleepScores` | Its inner names are not documented. Decide with a real record |

**Private text that is kept:** activity names and descriptions, as approved. They can contain places or people, so they
are never logged, never in error text, and shown only in the owner's own interface.

### Removing a field

If a later policy no longer allows a field that is already stored:

1. New reads stop keeping it at once.
2. Stored copies are **redacted** in every place: revisions, snapshots, canonical columns, statuses and
   dependent results. As built in M2.6, the revision keeps its number and times and is marked as redacted, so it does not look like a change at Garmin.
3. Old results that used the field become `invalidated`.

This is the one case, with deletion, in which history is deliberately lost, because privacy ranks above
reproducibility. Step 2 needs the owner's confirmation each time. It refuses damaged records, and fields that identity, time or another
result depends on. Sample blocks of recordings are not supported.

## Original files and FIT

The owner approved [44 fields](fit-recordings.md#storage-policy-for-fit-version-1). Storage is built and tested with
synthetic files. The files of the owner's check were deleted, and nothing real is stored.

**While processing:** memory or a private temporary folder (mode 700, files 600), outside backups and logs. Limits on
packed size, unpacked size and number of entries, checked before unpacking. Entry names are never used as paths.
Links are refused. The format is checked before parsing. The parser runs with time and memory limits. Files are
deleted on success and on failure, and a cleanup at the start removes leftovers of a crash. This is built, and the
numbers are in [original activity files](../integrations/garmin-files.md#limits).

**Kept afterwards:** only allowlisted decoded values, and provenance: activity, operation, retrieval time, parser
and FIT profile versions, decoding status, and policy and normalization versions.

**Never kept:** the file, coordinates, device identifiers, or a hash of the original file. That hash would
identify the unfiltered file. Keeping it would need its own approval.

**What this costs.** Values the parser did not decode are gone. A better parser needs the file again, if Garmin
still offers it. Stored samples cannot replace it.

**Where decoded samples live (Owner).** The filtered samples are kept twice: compressed and unchanged in
`raw_sample_blocks`, and as rows in `core_activity_samples`. Then canonical rows can be rebuilt when a unit or rule
changes. Measured with synthetic recordings, a sample takes 16 to 20 bytes compressed and about 50 as a row. For 20 million
that would be roughly 0.4 GB and 1 GB. This is an estimate, and real data will differ.

**Deletion.** Blocks go with their revision, and samples and laps with their recording. A revision that a recording still names
cannot be deleted, so the canonical rows must go first. A deleted activity cannot return through its file, because
suppression is checked before both steps.

## Retention

| Data | Kept |
|---|---|
| Authorized observations, revisions, versions, provenance | Indefinitely, until the owner deletes them |
| Batches and retrievals | Same. They are provenance and not logs |
| Operational logs, and the requests, executions and finished items of synchronization | 30 days. The last successful execution stays until there is a newer one |
| Random text of the system for the present start of the computer, which synchronization uses to recognize a restart | Replaced at the next start. It is in no log and no answer of the API |
| Which days were read, open items, noted absences, results of file checks | Indefinitely. They hold dates, identifiers and fixed codes, and **no measurement, address, header, token or message** |
| Backups | 90 days, rolling |
| Original files, unfiltered answers | Never beyond processing |

## Deletion

| Event | Effect in Superset |
|---|---|
| Garmin's answer is empty, or lacks a record | None |
| Garmin says that a record does not exist (404 for one activity) | Recorded as an issue. Data stays |
| Owner deletes something in Superset | Permanent deletion, below |
| Owner wants it hidden for a while | Not deletion. No such feature is planned |
| Privacy policy no longer allows a field | Redaction, above |

```mermaid
flowchart TD
  A[Owner chooses items and sees what depends on them] --> B[Write the request to the ledger outside the database]
  B --> C[One transaction]
  C --> C1[Runs that used them: invalidated, results removed]
  C1 --> C2[Observations, with versions, lineage, statuses, samples]
  C2 --> C3[Raw records of every operation, with revisions]
  C3 --> C4[Suppressions, deletion marked complete]
  C4 --> D[Remove files, if any were approved]
  D --> E[Clean freed pages and the WAL file]
  E --> F[New backup]
```

The order matters: the database refuses to delete a source revision that something canonical still uses. If a
process stops after B, `superset_admin.R resume` completes it, and until then no backup or synchronization begins. Built in M2.6. Use it as
described in [backup and recovery](../backup-and-recovery.md#deleting-and-removing-fields).

Deleting a run's results also removes an aggregate that contained the deleted value. The run remains as a
marked shell without results.

### Preventing re-import

Without a trace, the next synchronization would bring the item back. `meta_deletion_suppressions` keeps:

| Question | Answer |
|---|---|
| What remains? | Source, kind of data, identity key and the deletion's random number. For daily data the key is a date |
| What does it reveal? | That something existed there and was deleted. No measurement, name or time of day |
| Why is it needed? | To recognize the item before saving it |
| How is it protected? | Like the rest of the database: private file, encrypted backups |
| How long? | Until the owner removes it |
| Can the owner remove it? | Not built yet. Then the next read may import the item again. This is said before removal |

**So deletion does not leave no trace.** The interface must say so.

**Plain key, approved by the owner in December 2026 (OD-03).** The alternative was a keyed hash. An HMAC with a secret outside the database would hide the date or
number. But the secret must be on the same machine, guards one small table beside much more sensitive data,
and if it is lost, deleted data returns.

Weight has a weak identity, so an edited time at Garmin could bring a deleted measurement back as a new one.

### What deletion can promise

| Level | Meaning |
|---|---|
| Logical | Rows are gone and no query finds them. Immediate |
| File | Freed pages are overwritten and the WAL file is emptied. Every connection turns `PRAGMA secure_delete` on, and each deletion ends with `VACUUM` and `wal_checkpoint(TRUNCATE)` |
| Device | **Not promised.** SSDs, file system snapshots and system backups such as Time Machine can keep old blocks |
| Backups | Gone when the last backup containing it expires, at most 90 days later |

Open readers can delay emptying the WAL file, so the procedure checks the result and tries again.

### Backups and deletion (**Owner**)

**Decided: A, and B on request.** Built in M2.6.

Ninety days of backups and immediate permanent deletion cannot both hold. This is the one real tension
between approved rules.

| Choice | Effect |
|---|---|
| **A. Expire (proposed default)** | Data stays in encrypted backups for up to 90 days. A restore applies the ledger, so it never returns to use |
| **B. Purge now (proposed option)** | Make and verify a new backup, then destroy all older ones. Deletion is complete at once, and up to 90 days of recovery points are lost |
| C. Rewrite each backup | Decrypts and rebuilds up to 90 files. Complex, and it breaks their verification. Not recommended |

**The ledger.** A record of deletions inside the database is useless when an older database is restored. A second
copy therefore lives beside the backups, encrypted like them, and holds only what suppressions hold.

- Keys use the source's name and the identity key, never internal numbers. After a restore, SQLite may give the
  same number to something else, and the wrong item would be deleted.
- It is written **before** the database is changed.
- It is exempt from the 90 days. Entries end when the owner removes a suppression, but not before the last backup
  that could contain the item has expired.
- A restore without a readable ledger stops and asks the owner.
