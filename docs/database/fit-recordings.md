# Samples and laps from FIT files

**Status: approved by the owner on December 27, 2026 (Gate 2 of M2.4), and built with synthetic files.** No real recording
is stored. Part of the [database design](../data-model.md). This page is the authority for which fields are kept, how, and
what they mean. The tables are in [migration 0004](../../backend/migrations/0004_activity_recordings.sql).

**Evidence.** The FIT profile **documents** every field. None is **verified** against Garmin's own display. In the owner's
[first check](../milestones/m2.4b-report.md), every listed field that was present had the listed type. In the
[last one](../milestones/m2.4-report.md#the-last-check), the rule for laps placed the samples of one real recording.

## Storage policy for FIT, version 1

44 fields: 17 for samples, 24 for laps and 3 for timer events. The policy is
`backend/definitions/storage-policy/fit/1/original_file.json`, and a test compares it with a list written by hand. It names a
message and field **number**. Whatever is not on the list is dropped in memory, before anything is hashed or saved.

**The same for every field:**

- **Kept as** the whole number stored in the file, exactly, with its type, scale, offset and unit stated once per block.
  Value = number / scale - offset, applied once, at normalization. An enum is a code and is never calculated with.
- **Why a value is missing** stays known: `invalid` (the highest number of the type: 255, 65,535 or 4,294,967,295), `absent`
  (not in the file), `wrong_type` (stored as another type, so not kept) or `unreadable` (a list, or the same field twice).
  All become `NULL` in the canonical tables. Zero stays zero.
- **Evidence:** number, type, scale, offset and unit are the same in the profile versions 21.171, 21.188, 21.195 and 21.223.
  The owner's files use 21.186. Its own table was not available, so this is strong but indirect.

### Samples: message 20, `record`

| No. | Field | Type | Scale, offset | Unit | Becomes | Why |
|---:|---|---|---|---|---|---|
| 253 | `timestamp` | uint32 | 1, 0 | s since 1989-12-31 UTC | `offset_ms` | When |
| 3 | `heart_rate` | uint8 | 1, 0 | bpm | `hr_bpm` | Core measurement |
| 5 | `distance` | uint32 | 100, 0 | m, cumulative | `distance_m` | Core measurement |
| 73 | `enhanced_speed` | uint32 | 1000, 0 | m/s | `speed_mps` | Core measurement |
| 6 | `speed` | uint16 | 1000, 0 | m/s | `speed_mps` | Older form of 73 |
| 78 | `enhanced_altitude` | uint32 | 5, 500 | m | `elevation_m` | Core measurement |
| 2 | `altitude` | uint16 | 5, 500 | m | `elevation_m` | Older form of 78 |
| 4 | `cadence` | uint8 | 1, 0 | rpm | `cadence_rpm` | Core measurement |
| 53 | `fractional_cadence` | uint8 | 128, 0 | rpm | `cadence_rpm` | The rest of 4 |
| 7 | `power` | uint16 | 1, 0 | W | `power_w` | Core measurement |
| 39 | `vertical_oscillation` | uint16 | 10, 0 | mm | Raw only | Running form |
| 41 | `stance_time` | uint16 | 10, 0 | ms | Raw only | Running form |
| 85 | `step_length` | uint16 | 10, 0 | mm | Raw only | Running form |
| 83 | `vertical_ratio` | uint16 | 100, 0 | % | Raw only | Running form |
| 87 | `cycle_length16` | uint16 | 100, 0 | m | Raw only | Distance per cycle. Its relation to step length is not stated |
| 29 | `accumulated_power` | uint32 | 1, 0 | W | Raw only | A running total. **Not energy** |
| 42 | `activity_type` | enum | none | none | Raw only | Kind of movement |

### Laps: message 19, `lap`

| No. | Field | Type | Scale, offset | Unit | Becomes | Why |
|---:|---|---|---|---|---|---|
| 2 | `start_time` | uint32 | 1, 0 | s since 1989-12-31 UTC | `start_offset_ms` | Boundary |
| 7 | `total_elapsed_time` | uint32 | 1000, 0 | s | `elapsed_s` | Boundary, includes pauses |
| 8 | `total_timer_time` | uint32 | 1000, 0 | s | `timer_s` | Without pauses |
| 9 | `total_distance` | uint32 | 100, 0 | m | `distance_m` | Core measurement |
| 15 | `avg_heart_rate` | uint8 | 1, 0 | bpm | `avg_hr_bpm` | Garmin's own average |
| 110 | `enhanced_avg_speed` | uint32 | 1000, 0 | m/s | `avg_speed_mps` | Garmin's own average |
| 13 | `avg_speed` | uint16 | 1000, 0 | m/s | `avg_speed_mps` | Older form of 110 |
| 17 | `avg_cadence` | uint8 | 1, 0 | rpm, strides/min for running | `avg_cadence_rpm` | Garmin's own average |
| 80 | `avg_fractional_cadence` | uint8 | 128, 0 | rpm | `avg_cadence_rpm` | The rest of 17 |
| 19 | `avg_power` | uint16 | 1, 0 | W | `avg_power_w` | Garmin's own average |
| 21 | `total_ascent` | uint16 | 1, 0 | m | `elevation_gain_m` | Core measurement |
| 22 | `total_descent` | uint16 | 1, 0 | m | `elevation_loss_m` | Core measurement |
| 24 | `lap_trigger` | enum | none | none | `lap_trigger` | Manual or automatic lap |
| 253 | `timestamp` | uint32 | 1, 0 | s since 1989-12-31 UTC | Raw only | Time of writing. **Never a boundary** |
| 16 | `max_heart_rate` | uint8 | 1, 0 | bpm | Raw only | The device's maximum |
| 111 | `enhanced_max_speed` | uint32 | 1000, 0 | m/s | Raw only | The device's maximum |
| 14 | `max_speed` | uint16 | 1000, 0 | m/s | Raw only | Older form of 111 |
| 20 | `max_power` | uint16 | 1, 0 | W | Raw only | The device's maximum |
| 33 | `normalized_power` | uint16 | 1, 0 | W | Raw only | The device's estimate |
| 11 | `total_calories` | uint16 | 1, 0 | kcal | Raw only | The device's estimate |
| 77 | `avg_vertical_oscillation` | uint16 | 10, 0 | mm | Raw only | Running form |
| 79 | `avg_stance_time` | uint16 | 10, 0 | ms | Raw only | Running form |
| 118 | `avg_vertical_ratio` | uint16 | 100, 0 | % | Raw only | Running form |
| 120 | `avg_step_length` | uint16 | 10, 0 | mm | Raw only | Running form |

"Raw only" fields stay in the compressed copy. A column can be added later without downloading again.
A maximum recorded by the device is not the largest sample, and neither replaces the other.

### Timer: message 21, `event`

Only where `event` is 0 (timer) and `event_type` is 0 (start), 1 (stop), 4 (stop all), 8 (stop and disable) or 9 (the same for all).

| No. | Field | Type | Becomes | Why |
|---:|---|---|---|---|
| 253 | `timestamp` | uint32, seconds as above | Raw only | When the timer started or stopped |
| 0 | `event` | enum | Raw only | Limits this to the timer |
| 1 | `event_type` | enum | Raw only | Start or stop |

A gap between samples does not prove a pause. These rows show which gaps were one.

### Never kept

Latitude, longitude, bounds and tracks. Device, sensor and user messages, serial numbers and identifiers. Text of any
kind. Workout steps. Sessions, except their number. Developer fields. Unknown messages and fields. Everything else in the
profile, such as temperature, total work and left/right balance. The file, the archive, and a hash of either.

Another field needs a new version of the policy and the owner's approval.

## What the measurements mean

The [list of measurements](measurements.md#activity_samples) has each column with its sources, checks and limits. The rules behind it:

| Measurement | Rule | Limit |
|---|---|---|
| Speed, elevation | The profile expands the older field into the enhanced one, so both are the same quantity on the same scale. One valid: used. Both and equal: used. Both and different: `NULL` and the issue `source_disagreement`, as in [OD-06](open-decisions.md#od-06). No tolerance and no preferred form | How the device smooths them is not stated |
| Distance | Cumulative from the start of the recording. Never recalculated from speed | May repeat or jump. Kept as recorded |
| Cadence | `cadence` plus `fractional_cadence` if there. A fraction alone gives `NULL` | **Not steps per minute.** For running laps the profile says strides per minute, so steps would be twice as many. For running samples it only says rpm |
| Heart rate | As recorded. 0 bpm becomes `NULL` with the issue `positive`, as for other heart rates, and stays 0 in the block | Wrist or strap is unknown, because sensor messages are dropped |
| Power | As recorded | Running and cycling power are different estimates |
| Lap averages, gain, loss | Origin `device_aggregate` | Not compared with the activity's JSON summary, and never written over it |

## Time

1. A FIT time is a whole number of seconds since 1989-12-31 00:00:00 UTC. Samples, laps and events use the same
   type, epoch and scale.
2. **`time_base_utc`** is the earliest time among the kept samples and lap starts. It is a reference point and not the
   start of the activity. It never changes `core_activities.start_utc`.
3. `offset_ms` is whole milliseconds from it. `time_resolution_ms` is 1000. Nothing is rounded.
4. Samples keep the file's order. Repeated and backward times are kept. A missing time gives `NULL`.
5. **Timer events** keep their own full time in the block. One before the base is therefore not lost. It is a
   negative offset if calculated.
6. Numbers below 0x10000000 count from when the device was switched on. The base is then `NULL`, and offsets stay valid
   within the recording. A recording that mixes both kinds is refused.
7. **Compressed times.** A FIT file may store only the last five bits of a time. The full time is then put together from the time
   before it. The block marks these rows as `rebuilt`, because the file never contained that number.

### Where a lap ends

**End = start + elapsed time.** This is [Garmin's own rule](https://forums.garmin.com/developer/fit-sdk/b/news-announcements/posts/important-fit-activity-file-message-change).
The message's timestamp is only when it was written: near the end on older devices, near the start of the file on newer ones.
A lap without a start or elapsed time has no boundary, and none is guessed.

### Which lap a sample is in

Calculated by `sample_laps()` when needed and not stored. Starts are whole seconds and elapsed times are not, so neighbouring
laps can share up to a second or leave a gap. What is known and what is inferred are separate columns:

| `basis` | Case | `lap` | `inferred_lap` |
|---|---|---|---|
| `exact` | start <= time < end for one lap | That lap | The same |
| `rounding` | In several laps that share at most 1 s | None | The one that starts last |
| `adjacent` | In none, but within 1 s of a start or end | None | The one that has just ended, if any |
| `ambiguous` | In several laps that share more than 1 s, **however near an edge is** | None | None |
| `outside` | In none, and not near one | None | None |
| `no_time` | The sample has no time | None | None |

`near_edge` marks every sample within 1 s of a boundary, also an exact one. The second is the resolution of FIT times and is not
used as a tolerance for anything else. The owner's check counts the same cases.

## Stored form

One text for each kind of block, format `fit-block/1`: JSON with one array per field, in the order of the file.

```json
{"fields":{"heart_rate":{"invalid":[[2,1]],"number":3,"offset":0,"scale":1,"type":"uint8","unit":"bpm","values":[120,null,124]}},
 "format":"fit-block/1","kind":"samples","message":20,"rows":3}
```

- A reason is a list of `[first row, number of rows]`. A field without any value has no `values`.
- Names are in byte order and there are no spaces, so the same content always gives the same text. **SHA-256 covers this text** and
  not the compressed bytes, which could differ between versions of the library.
- A block is not protected against somebody who can write to the database and hides bytes in the compressed part on purpose. They never
  become a value, because the hash covers the text.
- Compressed as ordinary gzip with R's own zlib. `gzip -dc` reads it.
- A block describes itself, so it can be read without the policy that made it.
- **Nothing read back is trusted.** Unpacking stops at the stated size and never passes 32 MiB. Size, hash, format, row count, types and
  ranges are checked. A damaged block stops the work, and the current recording stays.

Limits: 50,000 samples (14 hours at one each second), 5,000 laps and 20,000 timer events for each recording. **The memory limit can come
first.** 40,000 samples with 25 fields in the file were read, about 11 hours. 60,000 with 41 fields were refused. A refused recording is reported
and changes nothing.

## Revisions and rebuilding

A recording is a raw record of its own, operation `original_file`, with the [identity](identity-and-revisions.md#identity) of its
activity. The revision's payload holds the hashes and row counts of the blocks, the number of sessions, the protocol
and profile versions of the file, and the names of the unsupported parts. It is checked against its own hash before use. The rules for [revisions](identity-and-revisions.md#revisions) are the usual ones.

- **A new decoder that reads the same content makes no revision**, only another validation. If content changes together with the
  decoder or policy, the cause is `undetermined`, because the file is gone and cannot be read again.
- A decoder that recognizes more unsupported parts does make a revision, because the list of them belongs to it.
- An earlier policy is named only if its files are still the same. Otherwise the recording stays as it is, with `definition_invalid`.
- `core_activity_recordings` names the exact revision and the exact rules of the current samples and laps: the policy, format and
  decoder that its blocks were read with, and the dictionary and normalization used now.
- **What can be rebuilt:** the blocks hold every kept number, reason, time and order, forever and without any code of ours.
  Samples and laps of any earlier revision can be calculated again from its blocks. The result is identical only
  with the same rules. The version names say which ones were used, and Git has their code. If that code no longer runs, the
  earlier interpretation cannot be promised, but its source values can. No copy of old samples is kept.

## Writing

1. Download, archive, decoding, filtering and compression happen before the database is locked.
2. **Raw step**, one transaction: suppression is checked, then revision, three blocks, retrieval, validation and counts are saved.
3. **Canonical step**, one transaction: suppression is checked again, and that the revision is still the current one. Then the
   whole recording is replaced. If a newer revision arrived, the work starts again with that one, at most three times.

If a step fails, everything before it stays as it was. An activity that is not stored yet gives `no_activity`: its recording waits in the
raw layer and creates nothing.

`raw_validation_issues` records what could not be used, as a listed path and a fixed code. There is no status row for each sample.
Each combination of rules that interprets a revision has its own result, so new rules also record the problems they find.

**Before the canonical step** it is checked whether the file [belongs to its activity](../integrations/synchronization.md#does-a-file-belong-to-its-activity).
A file that contradicts it stays in the raw layer and is not used. Each result is a row in `core_recording_checks`.

The schema alone would let a recording name a revision of another operation. The code cannot.

## Not supported

| Case | Result |
|---|---|
| More than one session (multisport) | Refused: `several_sessions`. Needs a design of its own |
| More than one FIT recording in an archive | Refused: `several_recordings` |
| Both kinds of clock, also when only a lap's message time differs | Refused: `mixed_clocks` |
| Another format, or a FIT file that is no activity | Refused: `no_recording`, `not_an_activity` |
| Neither samples nor laps | Refused: `empty_recording` |
| Laps without samples | Laps are kept, with zero samples |
| Swimming lengths, heart rate variability, strength sets, developer fields, other timer events | Left out, and named as `unsupported` in the issues. The rest is kept |

A refused file saves nothing, and an earlier recording stays.

## Size and speed

Measured in M2.4c with synthetic recordings of 100 to 10,000 samples on the owner's Mac. The numbers are in the
[M2.4 report](../milestones/m2.4-report.md#performance). In short: 16 to 20 bytes compressed and about 50 bytes as a row for each
sample. The raw copy adds about a third to the rows, and not the fifth that was estimated for fewer fields.
