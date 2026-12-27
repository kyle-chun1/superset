# Samples and laps from FIT files

**Status: proposed, not approved and not built.** For the owner's review at Gate 2 of [M2.4](../milestones/m2.4b-report.md).
Part of the [database design](../data-model.md).

**Evidence.** Every field below is **documented** by the FIT profile, and none is **verified** against Garmin's own display.
Which of them the owner's files contain is not recorded here yet, see the [report](../milestones/m2.4b-report.md#what-is-missing).

## Storage policy for FIT, version 1

A list of its own, `backend/definitions/fit-storage-policy/1/`, in the style of the existing storage policy. It names a
message and field **number**. Whatever is not on the list is dropped in memory, before anything is hashed or saved.

**The same for every field:**

- **Kept as** the whole number stored in the file, exactly, with scale, offset and unit stated once per block. Value =
  number / scale - offset, applied once, at normalization.
- **Invalid** is the highest number of an unsigned type (255, 65,535 or 4,294,967,295). It is kept as "invalid", apart from
  "not in the file". Both become `NULL` in the canonical tables. Zero stays zero.
- **A stored type other than the listed one:** the field is not kept, and this is recorded.
- **Evidence:** FIT profile. Number, type, scale, offset and unit are the same in 21.171, 21.188, 21.195 and 21.223.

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

Running form stays in the compressed copy. A column can be added later without downloading again.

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

Lap maximums are left out, because the samples show them.

### Pauses: message 21, `event`, only where `event` is 0 (timer)

| No. | Field | Type | Becomes | Why |
|---:|---|---|---|---|
| 253 | `timestamp` | uint32, seconds as above | Raw only | When the timer started or stopped |
| 0 | `event` | enum | Raw only | Limits this to the timer |
| 1 | `event_type` | enum | Raw only | Start or stop |

**An addition to the approved design, and a decision for the owner.** The file is deleted, and a gap between samples does not
prove a pause. Without these few rows the difference is lost until the file is downloaded again.

### Never kept

Latitude, longitude, bounds and tracks. Device, sensor and user messages, serial numbers and identifiers. Text of any
kind. Workout steps. Sessions. Developer fields. Unknown messages and fields. Everything else in the profile, such as
temperature, calories and left/right balance. The file, the archive, and a hash of either.

## What the measurements mean

| Measurement | Rule | Limit |
|---|---|---|
| Speed, elevation | The profile expands the older field into the enhanced one, so both are the same quantity. One present: used. Both and equal: used. Both and different: `NULL` and counted, as in [OD-06](open-decisions.md#od-06) | How the device smooths them is not stated |
| Distance | Cumulative from the start of the recording. Never recalculated from speed | May repeat or jump. Kept as recorded |
| Cadence | `cadence` plus `fractional_cadence` if there. A fraction alone gives `NULL` | **Not steps per minute.** For running laps the profile says strides per minute, so steps would be twice as many. For running samples it only says rpm |
| Power | As recorded | Running and cycling power are different estimates |
| Heart rate | As recorded | Wrist or strap is unknown, because sensor messages are dropped |
| Lap averages, gain, loss | Origin `device_aggregate` | Not compared with the activity's JSON summary, and never written over it |

Dictionary entries follow after approval, as version 2, since version 1 is not changed.

## Time

1. A FIT time is a whole number of seconds since 1989-12-31 00:00:00 UTC. Samples, laps, sessions and events use the same
   type, epoch and scale, and one function reads them all.
2. **`time_base_utc`** is the earliest time among the kept samples and lap starts. It is a reference point and not the
   start of the activity. It never changes `core_activities.start_utc`.
3. `offset_ms` is whole milliseconds from it. `time_resolution_ms` is 1000. Nothing is rounded.
4. Samples keep the file's order. Repeated and backward times are kept. A missing time gives `NULL`.
5. Numbers below 0x10000000 count from when the device was switched on. The base is then `NULL`, and offsets stay valid
   within the recording. A recording that mixes both kinds is refused.

### Where a lap ends

**End = start + elapsed time.** This is [Garmin's own rule](https://forums.garmin.com/developer/fit-sdk/b/news-announcements/posts/important-fit-activity-file-message-change).
The message's timestamp is only when it was written: near the end on older devices, near the start of the file on newer ones.

Membership of samples is calculated when needed and not stored:

- A lap includes its start and not its end.
- Starts are whole seconds and elapsed times are not, so neighbours can overlap or part by less than a second. Such a
  sample belongs to the lap with the latest start. The last sample may lie up to 1 s after the last lap's end.
- A sample in laps that overlap by more than 1 s is ambiguous, and one in no lap stays without a lap. Neither is assigned.
- A lap without a start or elapsed time has no boundary. None is guessed.

## Changes to the approved schema

Compared with the [sketch](schema.md) of M2.1:

| Table | Change | Why |
|---|---|---|
| `raw_sample_blocks` | Third kind `timer_events` | See pauses |
| `core_activity_recordings` | Add `raw_revision_id` and `pipeline_version_id` | The recording must name the exact blocks and rules it came from |
| `core_activity_samples` | `cadence_spm` becomes `cadence_rpm` | The unit in the file. Steps per minute would need an unproven doubling |
| `core_activity_laps` | `duration_s` becomes `elapsed_s` and `timer_s` | Two quantities, with and without pauses |
| | `end_offset_ms` dropped | Files do not contain an end. It follows from start and elapsed time |
| | `avg_cadence_spm` becomes `avg_cadence_rpm` | As above |
| | Add `avg_speed_mps`, `elevation_loss_m` | Recorded summaries that the specification names |

No table is added. Also proposed:

- **Block:** one per kind and revision. Plain JSON, one array per field, compressed with the gzip built into R. The hash
  covers the JSON before compression. Size limits are set from measurements in M2.4c.
- **Revision payload:** counts, block hashes and the file's profile version. Parser and field table versions belong to the
  pipeline version, so a new parser that reads the same content does not make a new revision. If content changes together with
  the parser, the cause is recorded as `undetermined`.
- **Why a value is missing:** `NULL` in the table, and the exact reason in the block. No status row for each sample.

## Not supported

| Case | Proposal |
|---|---|
| More than one session (multisport) | Refused with a clear status. Needs a design of its own: in the one public example with seven sessions, sessions overlap and leave gaps |
| More than one FIT recording in an archive | Refused |
| A recording without samples | Laps are kept, with zero samples |
| Swimming lengths, heart rate variability, strength sets | Not read |
