# Garmin capabilities and evidence

What has been shown about Garmin's data, how it was shown, and what is still open. The rules of
the API itself are in [garmin.md](garmin.md).

**Source of the live evidence:** owner-operated live checks in December 2026. A sanitized summary
of fields and counts was reviewed and transcribed by the planning assistant. The implementation
agent saw that summary only: not the full report, not a value, and not an account. The field
lists below are therefore selected and not complete.

## Evidence levels

| Level | Meaning |
|---|---|
| A. Documented | Garmin's documentation or official client says so |
| B. Synthetic | The adapter behaves correctly with invented responses |
| C. Live endpoint | A real request succeeded. An empty answer is enough |
| D. Live records | Real records arrived and passed the adapter's checks |
| E. Semantic | Meaning, unit, time and identity are settled well enough to store or analyze |

These are separate. A field that is present may still be misunderstood. The adapter checks a
chosen set of fields and not the whole schema. The report's types are R's types and not units.

## Matrix

| Operation | A | B | C | D | E | Records in the past week |
|---|---|---|---|---|---|---|
| `activity_list` | Yes | Yes | Yes | **Yes** | No | 2 valid, 0 invalid |
| `activity_detail` | Yes | Yes | Yes | **Yes** | No | 1 valid, 0 invalid |
| `daily_summary` | Yes | Yes | Yes | **Yes** | No | 2 valid, 0 invalid |
| `sleep_daily` | Yes | Yes | Yes | Not verified | No | 0 |
| `hrv_daily` | Yes | Yes | Yes | Not verified | No | 0 |
| `weight` | Yes | Yes | Yes | Not verified | No | 0 |

Routes and schemas are in [garmin.md](garmin.md#routes), and the runs are described in
[M1.3 progress](../milestones/m1.3-progress.md).

- **Sleep, HRV and weight:** the live endpoint is verified, a response with records is not. They
  are supported. Only the two checked weeks are known to be empty, and nothing follows about the
  rest of the owner's Garmin history.
- **Five records are not five events.** The detail record describes one of the two listed
  activities, so the check saw two activities and two daily summaries.
- **The detailed activity is not identified.** The report withholds identifiers and names.

| Operation | Future use | Needed first |
|---|---|---|
| `activity_list`, `activity_detail` | Running history | Matching the two forms, time and identity rules |
| `daily_summary` | Recovery and daily energy | Meaning of resting heart rate, update rules |
| `sleep_daily` | Recovery | A real record, time format, stage coverage |
| `hrv_daily` | Recovery baselines | A real record, unit and method |
| `weight` | Body trends | A real record, body composition units, measured or typed in |

## Fields seen in real records

Presence only. **Units are what Garmin's OpenAPI document 1.0.0 states (level A).** No value was
compared with them.

### Activity list, 2 records

Seen in both records unless noted.

| Unit stated by Garmin | Fields |
|---|---|
| m | `distance`, `elevationGain`, `elevationLoss`, `avgElevation`, `minElevation`, `maxElevation` |
| s | `duration`, `movingDuration`, `elapsedDuration`, `minActivityLapDuration`, `hrTimeInZone_1` to `_5`, `powerTimeInZone_1` to `_5`, `fastestSplit_1000`, `_1609`, `_5000`. In one record only: `fastestSplit_10000`, `_21098` |
| m/s | `averageSpeed`, `maxSpeed`, `avgGradeAdjustedSpeed`, `maxVerticalSpeed` |
| bpm | `averageHR`, `maxHR` |
| W | `avgPower`, `maxPower`, `normPower` |
| steps/min | `averageRunningCadenceInStepsPerMinute`, `maxRunningCadenceInStepsPerMinute`, `maxDoubleCadence` |
| ms | `avgGroundContactTime` |
| cm | `avgStrideLength`, `avgVerticalOscillation` |
| kcal | `calories`, `bmrCalories` |
| ml | `waterEstimated` |
| min | `moderateIntensityMinutes`, `vigorousIntensityMinutes` |
| count | `steps`, `lapCount` |
| **none stated** | `vO2MaxValue`, `activityTrainingLoad`, `aerobicTrainingEffect`, `anaerobicTrainingEffect`, `avgVerticalRatio`, `differenceBodyBattery` |

Also seen: `activityId`, `activityUUID`, `activityName`, `activityType` (`typeId`, `parentTypeId`,
`typeKey`), `sportTypeId`, `manufacturer`, `startTimeGMT`, `startTimeLocal`, `endTimeGMT`,
`beginTimestamp` (ms since 1970 UTC), `trainingEffectLabel`, `aerobicTrainingEffectMessage`,
`anaerobicTrainingEffectMessage`, several flags, and split summaries.

### Activity detail, 1 record

In `summaryDTO`:

| Unit stated by Garmin | Fields |
|---|---|
| m | `distance`, `elevationGain`, `elevationLoss`, `avgElevation`, `minElevation`, `maxElevation` |
| s | `duration`, `movingDuration`, `elapsedDuration`, `minActivityLapDuration` |
| m/s | `averageSpeed`, `averageMovingSpeed`, `maxSpeed`, `avgGradeAdjustedSpeed`, `maxVerticalSpeed` |
| bpm | `averageHR`, `minHR`, `maxHR` |
| W | `averagePower`, `minPower`, `maxPower`, `normalizedPower` |
| steps/min | `averageRunCadence`, `maxRunCadence` |
| ms | `groundContactTime` |
| cm | `strideLength`, `verticalOscillation` |
| kcal | `calories`, `bmrCalories`, `totalWork` |
| ml | `waterEstimated` |
| min | `moderateIntensityMinutes`, `vigorousIntensityMinutes` |
| count | `steps` |
| **none stated** | `activityTrainingLoad`, `trainingEffect`, `anaerobicTrainingEffect`, `verticalRatio`, `differenceBodyBattery` |

Also seen: `activityName`, `activityUUID.uuid`, `activityTypeDTO`, `eventTypeDTO`,
`timeZoneUnitDTO.timeZone`, `summaryDTO.startTimeGMT`, `startTimeLocal` and `trainingEffectLabel`,
`metadataDTO.lapCount`, `lastUpdateDate`, `uploadedDate` and `fileFormat.formatKey`, and split
summaries. Several optional metadata fields were null.

### Daily summary, 2 records

| Group | Fields | Stated by Garmin |
|---|---|---|
| Heart rate | `heartRate.minValue`, `maxValue`, `restingValue` | Lowest and highest 2-minute average. Resting falls back to the day's minimum |
| Energy | `calories.burnedActive`, `burnedResting`, `burnedTotal` | "Calories", without saying kcal. Resting is a basal rate |
| Movement | `movement.steps`, `floorsAscended`, `floorsDescended`: `value`, `distanceInMeters`. `steps.goal` | Count and m |
| Intensity | `intensityMinutes.moderate`, `vigorous`, `goal` | Minutes for the day, but `goal` is **weekly** |
| Stress | `stress.avgLevel`, `maxLevel`, `qualifier`, durations in ms, and proportions | Garmin's own scale |
| Body Battery | `chargedValue`, `drainedValue`, `latestValue`, `minValue`, `maxValue`, `featureVersion`, `activityEvents`, two feedback events | Garmin's own scale |
| Respiration | `respiration.avgValue`, `minValue`, `maxValue`, `latestValue`, `latestTimestampGmt`, `algorithmVersion` | No unit |
| Identity and time | `uuid`, `source`, `calendarDate`, `includesActivityData`, `includesWellnessData`, `wellnessChronology` | Stability of `uuid` is not described |

Hydration and altitude fields were also present. A field being available does not add it to
superset's scope, and Body Battery does not permit a readiness score.

### Limits of these lists

- Lists inside a record are described by their first element. Split summaries therefore say
  nothing about the other splits, about laps, or about samples over time.
- `metadataDTO.fileFormat` names a format. It does not show what a download contains.

## Open questions of meaning

A unit in the documentation is a starting point. Until a row is settled, the field may be kept as
Garmin sent it, if storage is approved, but gets no canonical unit or value, is not converted
silently, and stays out of any statistic that needs the answer.

| Topic | Open |
|---|---|
| Duration | `duration`, `movingDuration` and `elapsedDuration` are different quantities. Garmin does not define how pauses are treated |
| Speed and pace | Average, moving, grade-adjusted and maximum speed differ. Which duration `averageSpeed` uses is not stated, so pace needs its own stated definition |
| Heart rate | Activity average, minimum and maximum, time in zones, daily minimum, and resting rate are separate. Zone limits are not in the record. Resting rate can be the daily minimum without a sign |
| Running power | Average, minimum, maximum and normalized. The method can differ between devices, and it is not stated |
| Running form | Cadence, stride length, ground contact, vertical oscillation and ratio: how they are averaged is not stated. The ratio has no stated unit |
| Same idea, two names | List and detail differ, such as `avgPower` and `averagePower`, `normPower` and `normalizedPower`, `avgStrideLength` and `strideLength`. Equality is not verified. Within split summaries, `avgStepLength` is in m and `strideLength` in cm |
| VO₂ max | Garmin's estimate. No unit or method is stated |
| Energy | Activity, basal and daily figures overlap. Adding activity energy to a daily total would count it twice. They are estimates, not measurements. `totalWork` in kcal is unusual and unexplained |
| Stress, Body Battery, training load and effect | Garmin's own scales. No physiological meaning is added and no composite score is built |
| Sleep | No real record. Time format and stage coverage are open |
| HRV | No real record. Unit, method, and nightly against rolling values are open |
| Weight | No real record. Measured or typed in, and body composition units, are open |

## Open questions of time and identity

For M2.1. No value was inspected, so formats below are Garmin's documentation.

| Time | Source | Open |
|---|---|---|
| Start and end | `startTimeGMT`, `endTimeGMT`, `beginTimestamp` | Whether they agree. The list and the detail use different text formats |
| Local date | `startTimeLocal`, `calendarDate` | Must be kept as sent, never recomputed from today's time zone |
| Historical zone | `timeZoneUnitDTO.timeZone`, in the detail only | Whether it is always present and valid |
| Upload and update | `metadataDTO.uploadedDate`, `lastUpdateDate`, in the detail only | Whether every change moves it |
| Retrieval and normalization | Recorded by superset | To be designed |

| Identity | Open |
|---|---|
| `activityId` | Uniqueness and stability after an edit. Large values must stay exact, so it is text in superset |
| `activityUUID` | Text in the list, an object holding `uuid` in the detail. Relation to `activityId` |
| Daily summary `uuid` | Whether it changes when the day is recalculated |
| HRV and weight | No identifier exists, so a rule is needed |
| List and detail of one activity | Must become one canonical activity |

The keys used are in [identity and revisions](../database/identity-and-revisions.md#identity).

## Paging and history

One small list of two activities was read to its end. That does not show the largest page, reading
many pages, load, uploads or deletions during a read, how long history is kept, or the real rate
limits. Records from about seven months earlier were returned. [Synchronization](synchronization.md) was built to be safe without
the answers. They can only come from the first careful import in M2.6, and the limits of the check stay as they are.

## Original files and FIT

The owner checked three past activities with a [bounded tool](garmin-files.md). The route works, and each download
held one readable FIT recording. What was seen is in the [report](../milestones/m2.4b-report.md), and what is stored is in
[samples and laps](../database/fit-recordings.md).

| Question | Level reached |
|---|---|
| Download, media type, archive, FIT version | D, three files |
| Fields of samples and laps, their types, sample times, pauses | D, three files. One kind of device cannot show what others write |
| Which samples lie in which laps | D, [one file](../milestones/m2.4-report.md#the-last-check). Summaries came first in it |
| Units | A. Not compared with Garmin's display |
| Multisport, swimming, strength, heart rate variability | A. Not supported |

## Privacy findings

Reviewed in M1.3b by reading the source, walking Garmin's published schemas with the adapter's own
filter, and trying invented records.

**Reported as withheld in the live check:**

| Operation | Fields |
|---|---|
| `activity_list` | `startLatitude`, `startLongitude`, `endLatitude`, `endLongitude`, `locationName`, `ownerId`, `ownerDisplayName`, `ownerFullName`, `ownerProfileImageUrlSmall`, `Medium`, `Large` |
| `activity_detail` | `startLatitude`, `startLongitude`, `endLatitude`, `endLongitude`, `locationName`, `userInfoDto`, `userProfileId`, `activityImages`, `videoUrl` |
| `daily_summary` | `userProfilePk` |

This shows that the report listed them as removed. It is not proof about every object in memory.

**Still in records after filtering.** They exist in memory only. The report can show their names,
never their values.

| Field | In the live summary | Recommendation for storage |
|---|---|---|
| `bodyBattery.activityEvents[].deviceId` | Name only | Exclude |
| `deviceId` in sleep and nap groups, `metadataDTO.sensors[].serialNumber` | No | Exclude |
| `diveInfo.buddy` | No | Exclude. It can name another person |
| `jetLag.tripName`, `userNote`, `kidSleepNote`, `diveInfo.equipments`, `ageGroup` | No | Exclude unless the owner wants them |
| `parentName`, `activityName` inside events | No | Follow the decision on activity names |
| Any field Garmin has not documented | Unknown | Exclude by default |

No approved feature needs a device identifier, and nothing uses one for record identity. One
reason to keep something: a change of device can shift a trend. The manufacturer and product
describe that without a serial number.

The storage list, which leaves these out, is in
[privacy and retention](../database/privacy-and-retention.md#storage-allowlist).

**Two requirements before storage (M2.1 decides, M2.2 builds):**

1. **Store by allowlist.** The present filter removes known names, so an unknown personal field
   would pass. That is acceptable in memory and not on disk.
2. **Settle the table above.**
