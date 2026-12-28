# Measurements

Generated from `backend/definitions/dictionary/1/` and `fit/1/` by `make measurements`. Do not edit.
The rules are in the [measurement dictionary](measurement-dictionary.md).

**`documented` means that Garmin states the meaning and unit.** No value has been compared
with Garmin's own display, so nothing is `verified`.

## activity

One row is one activity.

| Metric | Meaning | Column | Unit | Origin | Sources, first one first | Checks | Evidence | Limits |
|---|---|---|---|---|---|---|---|---|
| `activity.source_type` | **Activity type at the source.** Garmin's key for the type of activity. Superset's own type is mapped from it by activity_types.json. | `core_activities.source_type_key` | - | provider estimate | `activity_detail.activityTypeDTO.typeKey`<br>`activity_list.activityType.typeKey` | not empty | documented | Whether the device, Garmin or the owner chose it is not stated. |
| `activity.name` | **Name.** Name of the activity. Private. | `core_activities.name` | - | manual | `activity_detail.activityName`<br>`activity_list.activityName` | - | documented | Whether the owner or Garmin wrote it is not stated. |
| `activity.description` | **Description.** The owner's description of the activity. Private. | `core_activities.description` | - | manual | `activity_detail.description`<br>`activity_list.description` | - | documented | - |
| `activity.start_local` | **Local start.** Local date and time at which the activity began, as the source gave it. | `core_activities.start_local` | local time | direct | `activity_detail.summaryDTO.startTimeLocal` (local time), local_time<br>`activity_list.startTimeLocal` (local time), local_time | - | documented | Cut to the second. The fraction stays in the raw layer. An activity without it is not normalized. If the two forms disagree, it is empty. |
| `activity.start_utc` | **Start.** Instant at which the activity began. | `core_activities.start_utc` | UTC | direct | `activity_detail.summaryDTO.startTimeGMT` (UTC), utc_time<br>`activity_list.startTimeGMT` (UTC), utc_time<br>`activity_list.beginTimestamp` (ms since 1970), epoch_ms_to_utc | - | documented | Cut to the second. The fraction stays in the raw layer. |
| `activity.end_utc` | **End.** Instant at which the activity ended. | `core_activities.end_utc` | UTC | direct | `activity_list.endTimeGMT` (UTC), utc_time | - | documented | Only the list has it. It is never calculated from a duration. |
| `activity.time_zone` | **Time zone.** IANA time zone of the activity. | `core_activities.time_zone` | IANA zone | direct | `activity_detail.timeZoneUnitDTO.timeZone` (IANA zone) | known zone | documented | Only the detail has it. Checked against the difference between local and UTC start. |
| `activity.duration` | **Duration.** Duration of the activity. | `core_activities.duration_s` | s | device aggregate | `activity_detail.summaryDTO.duration` (s)<br>`activity_list.duration` (s) | finite, not negative | documented | How pauses are treated is not stated. Not the moving or elapsed duration. |
| `activity.moving_duration` | **Moving duration.** Time in motion. | `core_activities.moving_duration_s` | s | device aggregate | `activity_detail.summaryDTO.movingDuration` (s)<br>`activity_list.movingDuration` (s) | finite, not negative | documented | How Garmin decides that someone moves is not stated. |
| `activity.elapsed_duration` | **Elapsed duration.** Elapsed duration of the activity. | `core_activities.elapsed_duration_s` | s | device aggregate | `activity_detail.summaryDTO.elapsedDuration` (s)<br>`activity_list.elapsedDuration` (s) | finite, not negative | documented | - |
| `activity.distance` | **Distance.** Distance of the activity. | `core_activities.distance_m` | m | device aggregate | `activity_detail.summaryDTO.distance` (m)<br>`activity_list.distance` (m) | finite, not negative | documented | Whether it comes from GPS, a foot sensor or an edit is not stated. |
| `activity.elevation_gain` | **Elevation gain.** Total ascent. | `core_activities.elevation_gain_m` | m | device aggregate | `activity_detail.summaryDTO.elevationGain` (m)<br>`activity_list.elevationGain` (m) | finite, not negative | documented | - |
| `activity.elevation_loss` | **Elevation loss.** Total descent, as a positive number. | `core_activities.elevation_loss_m` | m | device aggregate | `activity_detail.summaryDTO.elevationLoss` (m)<br>`activity_list.elevationLoss` (m) | finite, not negative | documented | - |
| `activity.avg_elevation` | **Average elevation.** Average elevation. | `core_activities.avg_elevation_m` | m | device aggregate | `activity_detail.summaryDTO.avgElevation` (m)<br>`activity_list.avgElevation` (m) | finite | documented | - |
| `activity.min_elevation` | **Lowest elevation.** Lowest elevation. Can be negative. | `core_activities.min_elevation_m` | m | device aggregate | `activity_detail.summaryDTO.minElevation` (m)<br>`activity_list.minElevation` (m) | finite | documented | - |
| `activity.max_elevation` | **Highest elevation.** Highest elevation. Can be negative. | `core_activities.max_elevation_m` | m | device aggregate | `activity_detail.summaryDTO.maxElevation` (m)<br>`activity_list.maxElevation` (m) | finite | documented | - |
| `activity.avg_speed` | **Average speed.** Garmin's average speed. | `core_activities.avg_speed_mps` | m/s | device aggregate | `activity_detail.summaryDTO.averageSpeed` (m/s)<br>`activity_list.averageSpeed` (m/s) | finite, not negative | documented | Which duration it uses is not stated. Not the moving or grade-adjusted speed. |
| `activity.max_speed` | **Highest speed.** Garmin's highest speed. | `core_activities.max_speed_mps` | m/s | device aggregate | `activity_detail.summaryDTO.maxSpeed` (m/s)<br>`activity_list.maxSpeed` (m/s) | finite, not negative | documented | - |
| `activity.avg_hr` | **Average heart rate.** Average heart rate during the activity. | `core_activities.avg_hr_bpm` | bpm | device aggregate | `activity_detail.summaryDTO.averageHR` (bpm)<br>`activity_list.averageHR` (bpm) | finite, positive | documented | - |
| `activity.min_hr` | **Lowest heart rate.** Lowest heart rate during the activity. | `core_activities.min_hr_bpm` | bpm | device aggregate | `activity_detail.summaryDTO.minHR` (bpm) | finite, positive | documented | Only the detail has it. |
| `activity.max_hr` | **Highest heart rate.** Highest heart rate during the activity. | `core_activities.max_hr_bpm` | bpm | device aggregate | `activity_detail.summaryDTO.maxHR` (bpm)<br>`activity_list.maxHR` (bpm) | finite, positive | documented | - |
| `activity.energy` | **Energy.** Energy used during the activity, in kilocalories. | `core_activities.energy_kcal` | kcal | provider estimate | `activity_detail.summaryDTO.calories` (kcal)<br>`activity_list.calories` (kcal) | finite, not negative | documented | Whether it includes the basal energy is not stated. Never add the two. |
| `activity.basal_energy` | **Basal energy.** Basal metabolic energy during the activity. | `core_activities.basal_energy_kcal` | kcal | provider estimate | `activity_detail.summaryDTO.bmrCalories` (kcal)<br>`activity_list.bmrCalories` (kcal) | finite, not negative | documented | Overlaps with daily resting energy. |
| `activity.lap_count` | **Laps.** Number of laps. | `core_activities.lap_count` | count | device aggregate | `activity_detail.metadataDTO.lapCount` (count)<br>`activity_list.lapCount` (count) | finite, not negative, whole | documented | In some dive activities the detail counts dives. |
| `activity.is_manual` | **Entered by hand.** The activity was entered by hand and not recorded. | `core_activities.is_manual` | - | direct | `activity_detail.metadataDTO.manualActivity` | - | documented | Only the detail has it. |
| `activity.is_trimmed` | **Trimmed.** Part of the recording was removed. | `core_activities.is_trimmed` | - | direct | `activity_detail.metadataDTO.trimmed` | - | documented | Only the detail has it. |
| `activity.elevation_corrected` | **Corrected elevation.** Garmin uses corrected elevation data. | `core_activities.elevation_corrected` | - | direct | `activity_detail.metadataDTO.elevationCorrected` | - | documented | Only the detail has it. |
| `activity.avg_cadence` | **Average running cadence.** Steps per minute with both feet. | `core_running_activities.avg_cadence_spm` | steps/min | device aggregate | `activity_detail.summaryDTO.averageRunCadence` (steps/min)<br>`activity_list.averageRunningCadenceInStepsPerMinute` (steps/min) | finite, not negative | documented | Running only. Not cycling cadence, which counts turns. |
| `activity.max_cadence` | **Highest running cadence.** Highest number of steps per minute. | `core_running_activities.max_cadence_spm` | steps/min | device aggregate | `activity_detail.summaryDTO.maxRunCadence` (steps/min)<br>`activity_list.maxRunningCadenceInStepsPerMinute` (steps/min) | finite, not negative | documented | - |
| `activity.avg_stride_length` | **Average stride length.** Garmin's stride length for the activity. | `core_running_activities.avg_stride_length_m` | m | device aggregate | `activity_detail.summaryDTO.strideLength` (cm), cm_to_m<br>`activity_list.avgStrideLength` (cm), cm_to_m | finite, not negative | documented | Not a step length. How it is averaged is not stated. |
| `activity.avg_ground_contact` | **Average ground contact time.** Time a foot is on the ground. | `core_running_activities.avg_ground_contact_s` | s | device aggregate | `activity_detail.summaryDTO.groundContactTime` (ms), ms_to_s<br>`activity_list.avgGroundContactTime` (ms), ms_to_s | finite, not negative | documented | - |
| `activity.avg_vertical_oscillation` | **Average vertical oscillation.** Up and down movement of the body. | `core_running_activities.avg_vertical_oscillation_m` | m | device aggregate | `activity_detail.summaryDTO.verticalOscillation` (cm), cm_to_m<br>`activity_list.avgVerticalOscillation` (cm), cm_to_m | finite, not negative | documented | Not the vertical ratio. |
| `activity.avg_grade_adjusted_speed` | **Average grade-adjusted speed.** Garmin's speed corrected for slope. | `core_running_activities.avg_grade_adjusted_speed_mps` | m/s | provider estimate | `activity_detail.summaryDTO.avgGradeAdjustedSpeed` (m/s)<br>`activity_list.avgGradeAdjustedSpeed` (m/s) | finite, not negative | documented | The method is not stated. |
| `activity.avg_power` | **Average power.** Average running power. | `core_running_activities.avg_power_w` | W | provider estimate | `activity_detail.summaryDTO.averagePower` (W)<br>`activity_list.avgPower` (W) | finite, not negative | documented | The method is not stated. |
| `activity.max_power` | **Highest power.** Highest running power. | `core_running_activities.max_power_w` | W | provider estimate | `activity_detail.summaryDTO.maxPower` (W)<br>`activity_list.maxPower` (W) | finite, not negative | documented | The method is not stated. |
| `activity.normalized_power` | **Normalized power.** Garmin's normalized power. The list calls it norm power. | `core_running_activities.normalized_power_w` | W | provider estimate | `activity_detail.summaryDTO.normalizedPower` (W)<br>`activity_list.normPower` (W) | finite, not negative | documented | Not an average. The method is not stated. |

**Unresolved.** No canonical column. The value stays in the raw layer.

| Metric | Meaning | Source | Needed | Milestone |
|---|---|---|---|---|
| `activity.training_load` | **Training load.** Garmin's activity training load. | `activity_detail.summaryDTO.activityTrainingLoad`<br>`activity_list.activityTrainingLoad` | Garmin's definition of the scale | M5 |
| `activity.aerobic_effect` | **Aerobic training effect.** Garmin's aerobic training effect. | `activity_detail.summaryDTO.trainingEffect`<br>`activity_list.aerobicTrainingEffect` | Garmin's definition of the scale, and whether the detail's plain training effect is the aerobic one | M5 |
| `activity.anaerobic_effect` | **Anaerobic training effect.** Garmin's anaerobic training effect. | `activity_detail.summaryDTO.anaerobicTrainingEffect`<br>`activity_list.anaerobicTrainingEffect` | Garmin's definition of the scale | M5 |
| `activity.vo2max_estimate` | **VO2 max estimate.** Garmin's VO2 max value. | `activity_list.vO2MaxValue` | The unit in a Garmin document, or a comparison with Garmin's display | M5 |
| `activity.vertical_ratio` | **Vertical ratio.** Garmin's vertical ratio. | `activity_detail.summaryDTO.verticalRatio`<br>`activity_list.avgVerticalRatio` | Whether it is a percentage or a fraction. A comparison with Garmin's display would show it | M2.6 |

**Raw layer only.**

| Why | Operation | Paths |
|---|---|---|
| Identity. Used for the observation, not a measurement | `activity_detail` | `activityId` |
| Identity. Used for the observation, not a measurement | `activity_list` | `activityId` |
| Only the type key is used | `activity_detail` | `activityTypeDTO.typeId`, `activityTypeDTO.parentTypeId` |
| Only the type key is used | `activity_list` | `activityType.typeId`, `activityType.parentTypeId` |
| Time in zones needs the zone limits, which are not known. M5 | `activity_list` | `hrTimeInZone_1`, `hrTimeInZone_2`, `hrTimeInZone_3`, `hrTimeInZone_4`, `hrTimeInZone_5`, `powerTimeInZone_1`, `powerTimeInZone_2`, `powerTimeInZone_3`, `powerTimeInZone_4`, `powerTimeInZone_5` |
| Whether Garmin's or Superset's fastest splits are used is decided in M5 | `activity_list` | `fastestSplit_1000`, `fastestSplit_1609`, `fastestSplit_5000`, `fastestSplit_10000`, `fastestSplit_21098` |
| Documented, but the approved schema has no column | `activity_detail` | `summaryDTO.averageMovingSpeed`, `summaryDTO.minPower`, `summaryDTO.steps`, `summaryDTO.moderateIntensityMinutes`, `summaryDTO.vigorousIntensityMinutes`, `eventTypeDTO.typeKey` |
| Documented, but the approved schema has no column | `activity_list` | `steps`, `moderateIntensityMinutes`, `vigorousIntensityMinutes` |
| Provenance. Stays with the source record | `activity_detail` | `metadataDTO.lastUpdateDate`, `metadataDTO.uploadedDate`, `metadataDTO.isOriginal`, `metadataDTO.autoCalcCalories`, `metadataDTO.manufacturer`, `metadataDTO.fileFormat.formatKey` |
| Provenance. Stays with the source record | `activity_list` | `manufacturer` |

## body_measurement

One row is one measurement.

| Metric | Meaning | Column | Unit | Origin | Sources, first one first | Checks | Evidence | Limits |
|---|---|---|---|---|---|---|---|---|
| `body.measured_at` | **Time of measurement.** Instant of the measurement. | `core_body_measurements.measured_at_utc` | UTC | direct | `weight.timestampGMT` (ms since 1970), epoch_ms_to_utc | - | documented | No real record has been seen. Also the identity. |
| `body.local_date` | **Local date.** The owner's local date of the measurement. | `core_body_measurements.local_date` | local date | direct | `weight.calendarDate` (local date), local_date | - | documented | No real record has been seen. As Garmin gives it, never calculated from UTC. |
| `body.mass` | **Body mass.** Body weight. | `core_body_measurements.body_mass_kg` | kg | direct | `weight.weight` (kg) | finite, positive | documented | No real record has been seen. Garmin documents kilograms. Whether a scale measured it or a person typed it is not stated. |

**Unresolved.** No canonical column. The value stays in the raw layer.

| Metric | Meaning | Source | Needed | Milestone |
|---|---|---|---|---|
| `body.fat` | **Body fat.** Body fat measurement. | `weight.bodyFat` | A stated unit and a real record | M2.6 |
| `body.water` | **Body water.** Body water measurement. | `weight.bodyWater` | A stated unit and a real record | M2.6 |
| `body.bone_mass` | **Bone mass.** Bone mass measurement. | `weight.boneMass` | A stated unit and a real record | M2.6 |
| `body.muscle_mass` | **Muscle mass.** Muscle mass measurement. | `weight.muscleMass` | A stated unit and a real record | M2.6 |
| `body.bmi` | **Body mass index.** Body mass index measurement. | `weight.bmi` | A stated unit and a real record | M2.6 |

## daily_health

One row is one local day of one source.

| Metric | Meaning | Column | Unit | Origin | Sources, first one first | Checks | Evidence | Limits |
|---|---|---|---|---|---|---|---|---|
| `daily_health.covered_from` | **First data.** Instant of the first wellness data of the day. | `core_daily_health.covered_from_utc` | UTC | direct | `daily_summary.wellnessChronology.startTimestampGmt` (UTC), utc_time | - | documented | Cut to the second. The fraction stays in the raw layer. Data coverage, not the limits of the day. |
| `daily_health.covered_to` | **Last data.** Instant of the last wellness data of the day. | `core_daily_health.covered_to_utc` | UTC | direct | `daily_summary.wellnessChronology.endTimestampGmt` (UTC), utc_time | - | documented | Cut to the second. The fraction stays in the raw layer. Data coverage, not the limits of the day. |
| `daily_health.includes_wellness` | **Includes wellness data.** Whether the summary reflects wellness data. | `core_daily_health.includes_wellness` | - | direct | `daily_summary.includesWellnessData` | - | documented | - |
| `daily_health.includes_activity` | **Includes activity data.** Whether the summary reflects activity data. | `core_daily_health.includes_activity` | - | direct | `daily_summary.includesActivityData` | - | documented | - |
| `daily_health.steps` | **Steps.** Steps of the day. | `core_daily_health.steps` | count | device aggregate | `daily_summary.movement.steps.value` (count) | finite, not negative, whole | documented | - |
| `daily_health.step_distance` | **Step distance.** Distance of the steps of the day. | `core_daily_health.step_distance_m` | m | device aggregate | `daily_summary.movement.steps.distanceInMeters` (m) | finite, not negative | documented | Not the sum of activity distances. |
| `daily_health.floors_ascended` | **Floors up.** Floors climbed. | `core_daily_health.floors_ascended` | count | device aggregate | `daily_summary.movement.floorsAscended.value` (count) | finite, not negative | documented | The height of a floor is not stated. |
| `daily_health.floors_descended` | **Floors down.** Floors descended. | `core_daily_health.floors_descended` | count | device aggregate | `daily_summary.movement.floorsDescended.value` (count) | finite, not negative | documented | The height of a floor is not stated. |
| `daily_health.resting_hr` | **Resting heart rate.** Resting heart rate of the day. | `core_daily_health.resting_hr_bpm` | bpm | device aggregate | `daily_summary.heartRate.restingValue` (bpm) | finite, positive | documented | Can silently be the day's minimum if Garmin has no resting value. |
| `daily_health.min_hr` | **Lowest heart rate.** Lowest 2-minute average of the day. | `core_daily_health.min_hr_bpm` | bpm | device aggregate | `daily_summary.heartRate.minValue` (bpm) | finite, positive | documented | Can be the absolute minimum if no 2-minute average exists. |
| `daily_health.max_hr` | **Highest heart rate.** Highest 2-minute average of the day. | `core_daily_health.max_hr_bpm` | bpm | device aggregate | `daily_summary.heartRate.maxValue` (bpm) | finite, positive | documented | Can be the absolute maximum if no 2-minute average exists. |
| `daily_health.moderate_intensity` | **Moderate intensity.** Garmin's moderate intensity minutes. | `core_daily_health.moderate_intensity_min` | min | provider estimate | `daily_summary.intensityMinutes.moderate` (min) | finite, not negative | documented | The thresholds are not stated. |
| `daily_health.vigorous_intensity` | **Vigorous intensity.** Garmin's vigorous intensity minutes. | `core_daily_health.vigorous_intensity_min` | min | provider estimate | `daily_summary.intensityMinutes.vigorous` (min) | finite, not negative | documented | The thresholds are not stated. Not doubled. |
| `daily_health.stress_avg` | **Average stress.** Average Garmin stress level. | `core_daily_health.stress_avg` | garmin_scale | provider estimate | `daily_summary.stress.avgLevel` (garmin_scale) | finite, not negative | documented | Garmin's own scale. Not comparable with other sources and never combined into a score. |
| `daily_health.stress_max` | **Highest stress.** Highest Garmin stress level. | `core_daily_health.stress_max` | garmin_scale | provider estimate | `daily_summary.stress.maxLevel` (garmin_scale) | finite, not negative | documented | Garmin's own scale. Not comparable with other sources and never combined into a score. |
| `daily_health.body_battery_min` | **Body Battery, lowest.** Lowest value of the day. | `core_daily_health.body_battery_min` | garmin_scale | provider estimate | `daily_summary.bodyBattery.minValue` (garmin_scale) | finite, not negative | documented | Garmin's own scale. Not comparable with other sources and never combined into a score. |
| `daily_health.body_battery_max` | **Body Battery, highest.** Highest value of the day. | `core_daily_health.body_battery_max` | garmin_scale | provider estimate | `daily_summary.bodyBattery.maxValue` (garmin_scale) | finite, not negative | documented | Garmin's own scale. Not comparable with other sources and never combined into a score. |
| `daily_health.body_battery_charged` | **Body Battery, charged.** Increase over the day. | `core_daily_health.body_battery_charged` | garmin_scale | provider estimate | `daily_summary.bodyBattery.chargedValue` (garmin_scale) | finite, not negative | documented | Garmin's own scale. Not comparable with other sources and never combined into a score. |
| `daily_health.body_battery_drained` | **Body Battery, drained.** Decrease over the day, as a positive number. | `core_daily_health.body_battery_drained` | garmin_scale | provider estimate | `daily_summary.bodyBattery.drainedValue` (garmin_scale) | finite, not negative | documented | Garmin's own scale. Not comparable with other sources and never combined into a score. |

**Unresolved.** No canonical column. The value stays in the raw layer.

| Metric | Meaning | Source | Needed | Milestone |
|---|---|---|---|---|
| `daily_health.active_energy` | **Active energy.** Active calories of the day. | `daily_summary.calories.burnedActive` | Garmin writes only "calories" here. A comparison with Garmin's display would show whether they are kilocalories | M2.6 |
| `daily_health.resting_energy` | **Resting energy.** Basal calories of the day. | `daily_summary.calories.burnedResting` | Garmin writes only "calories" here. A comparison with Garmin's display would show whether they are kilocalories | M2.6 |
| `daily_health.total_energy` | **Total energy.** Total calories of the day. | `daily_summary.calories.burnedTotal` | Garmin writes only "calories" here. A comparison with Garmin's display would show whether they are kilocalories | M2.6 |
| `daily_health.avg_respiration` | **Average respiration.** Average respiration of the day. | `daily_summary.respiration.avgValue` | A stated unit | M2.6 |
| `daily_health.min_respiration` | **Lowest respiration.** Lowest respiration of the day. | `daily_summary.respiration.minValue` | A stated unit | M2.6 |
| `daily_health.max_respiration` | **Highest respiration.** Highest respiration of the day. | `daily_summary.respiration.maxValue` | A stated unit | M2.6 |

**Raw layer only.**

| Why | Operation | Paths |
|---|---|---|
| Identity. The date of the observation | `daily_summary` | `calendarDate` |
| Provenance. Stays with the source record | `daily_summary` | `uuid`, `source`, `bodyBattery.featureVersion`, `respiration.algorithmVersion` |
| Used only to state the offset from UTC at both ends | `daily_summary` | `wellnessChronology.startTimestampLocal`, `wellnessChronology.endTimestampLocal` |
| A weekly goal inside a daily record. Never a daily target | `daily_summary` | `intensityMinutes.goal` |
| Documented, but the approved schema has no column | `daily_summary` | `wellnessChronology.totalDurationInMillis`, `movement.steps.goal`, `movement.floorsAscended.distanceInMeters`, `movement.floorsDescended.distanceInMeters`, `stress.totalDurationInMillis`, `stress.restDurationInMillis`, `stress.activityDurationInMillis`, `stress.uncategorizedDurationInMillis`, `stress.lowStressDurationInMillis`, `stress.mediumStressDurationInMillis`, `stress.highStressDurationInMillis` |

## hrv_daily

One row is one night, by the date Garmin assigns.

**Unresolved.** No canonical column. The value stays in the raw layer.

| Metric | Meaning | Source | Needed | Milestone |
|---|---|---|---|---|
| `hrv.nightly_avg` | **Nightly HRV.** Average overnight HRV value. | `hrv_daily.lastNightAvg` | A stated unit and a real record | M2.6 |
| `hrv.nightly_5min_high` | **Highest 5-minute HRV.** Highest 5-minute average of the night. | `hrv_daily.lastNight5MinHigh` | A stated unit and a real record | M2.6 |
| `hrv.weekly_avg` | **Weekly HRV.** Average of the last 7 days. Not an observation of this night. | `hrv_daily.weeklyAvg` | A stated unit and a real record | M2.6 |
| `hrv.baseline_low_upper` | **Low range, upper limit.** Upper limit of Garmin's low range. | `hrv_daily.baseline.lowUpper` | A stated unit and a real record | M2.6 |
| `hrv.baseline_balanced_low` | **Balanced range, lower limit.** Lower limit of Garmin's balanced range. | `hrv_daily.baseline.balancedLow` | A stated unit and a real record | M2.6 |
| `hrv.baseline_balanced_upper` | **Balanced range, upper limit.** Upper limit of Garmin's balanced range. | `hrv_daily.baseline.balancedUpper` | A stated unit and a real record | M2.6 |

**Raw layer only.**

| Why | Operation | Paths |
|---|---|---|
| Identity. The date of the observation | `hrv_daily` | `calendarDate` |
| Without a usable HRV value there is no canonical table yet | `hrv_daily` | `status`, `createTimeStamp` |

## sleep

One row is one main sleep, by the date Garmin assigns.

| Metric | Meaning | Column | Unit | Origin | Sources, first one first | Checks | Evidence | Limits |
|---|---|---|---|---|---|---|---|---|
| `sleep.sleep` | **Sleep.** Measured sleep without naps. | `core_sleep_sessions.sleep_s` | s | device aggregate | `sleep_daily.sleepTimeSeconds` (s) | finite, not negative | documented | No real record has been seen. Stages are estimates of the device. |
| `sleep.deep` | **Deep sleep.** Time in deep sleep. | `core_sleep_sessions.deep_s` | s | device aggregate | `sleep_daily.deepSleepSeconds` (s) | finite, not negative | documented | No real record has been seen. Stages are estimates of the device. |
| `sleep.light` | **Light sleep.** Time in light sleep. | `core_sleep_sessions.light_s` | s | device aggregate | `sleep_daily.lightSleepSeconds` (s) | finite, not negative | documented | No real record has been seen. Stages are estimates of the device. |
| `sleep.rem` | **REM sleep.** Time in REM sleep. | `core_sleep_sessions.rem_s` | s | device aggregate | `sleep_daily.remSleepSeconds` (s) | finite, not negative | documented | No real record has been seen. Stages are estimates of the device. |
| `sleep.awake` | **Awake.** Time awake during the sleep window. | `core_sleep_sessions.awake_s` | s | device aggregate | `sleep_daily.awakeSleepSeconds` (s) | finite, not negative | documented | No real record has been seen. Stages are estimates of the device. |
| `sleep.unmeasurable` | **Unmeasurable.** Sleep that could not be classified. | `core_sleep_sessions.unmeasurable_s` | s | device aggregate | `sleep_daily.unmeasurableSleepSeconds` (s) | finite, not negative | documented | No real record has been seen. Stages are estimates of the device. |
| `sleep.naps` | **Naps.** Sum of all naps of the date. | `core_sleep_sessions.nap_total_s` | s | device aggregate | `sleep_daily.napTimeSeconds` (s) | finite, not negative | documented | No real record has been seen. Stages are estimates of the device. |
| `sleep.rem_capable` | **REM capable.** Whether the device can detect REM sleep. | `core_sleep_sessions.rem_capable` | - | direct | `sleep_daily.deviceRemCapable` | - | documented | No real record has been seen. Without it, a REM time of zero is not a measurement and becomes not_applicable. |
| `sleep.window_basis` | **Sleep window basis.** Garmin's word for how the sleep window was confirmed. | `core_sleep_sessions.window_basis` | - | direct | `sleep_daily.sleepWindowConfirmationType` | not empty | documented | No real record has been seen. |

**Unresolved.** No canonical column. The value stays in the raw layer.

| Metric | Meaning | Source | Needed | Milestone |
|---|---|---|---|---|
| `sleep.start_utc` | **Start.** Start of the sleep window in UTC. | `sleep_daily.sleepStartTimestampGMT` | A real record. Garmin types it as a date-time and describes it as milliseconds | M2.6 |
| `sleep.end_utc` | **End.** End of the sleep window in UTC. | `sleep_daily.sleepEndTimestampGMT` | A real record. Garmin types it as a date-time and describes it as milliseconds | M2.6 |
| `sleep.start_local` | **Local start.** Local start of the sleep window. | `sleep_daily.sleepStartTimestampLocal` | A real record. Garmin types it as a date-time and describes it as milliseconds | M2.6 |
| `sleep.end_local` | **Local end.** Local end of the sleep window. | `sleep_daily.sleepEndTimestampLocal` | A real record. Garmin types it as a date-time and describes it as milliseconds | M2.6 |
| `sleep.avg_hr` | **Average heart rate.** Not described by Garmin. | `sleep_daily.avgHeartRate` | A description and unit from Garmin | M2.6 |
| `sleep.avg_respiration` | **Average respiration.** Not described by Garmin. | `sleep_daily.averageRespirationValue` | A description and unit from Garmin | M2.6 |
| `sleep.avg_spo2` | **Average blood oxygen.** Not described by Garmin. | `sleep_daily.averageSpO2Value` | A description and unit from Garmin | M2.6 |

**Raw layer only.**

| Why | Operation | Paths |
|---|---|---|
| Identity. The date of the observation | `sleep_daily` | `calendarDate` |
| Provenance. Stays with the source record | `sleep_daily` | `id`, `sleepVersion`, `sleepFromDevice` |
| Documented, but the approved schema has no column | `sleep_daily` | `awakeCount` |

## activity_samples

One row is one recorded sample of one activity.

| Metric | Meaning | Column | Unit | Origin | Sources | Checks | Evidence | Limits |
|---|---|---|---|---|---|---|---|---|
| `sample.time` | **Time.** When the sample was recorded, in milliseconds from the recording's time base. | `core_activity_samples.offset_ms` | ms | direct | `original_file.samples.timestamp` (s since 1989-12-31 UTC), fit_time | finite, whole | documented | Whole seconds in the file. Can repeat, go back or be missing. |
| `sample.hr` | **Heart rate.** Heart rate as recorded. | `core_activity_samples.hr_bpm` | bpm | direct | `original_file.samples.heart_rate` (bpm), fit_scale | finite, positive | documented | Wrist or chest strap is not known. |
| `sample.speed` | **Speed.** Speed as recorded. | `core_activity_samples.speed_mps` | m/s | direct | `original_file.samples.enhanced_speed` (m/s), fit_scale<br>`original_file.samples.speed` (m/s), fit_scale | finite, not negative | documented | Two forms of one quantity. If both are valid and differ, the value is empty. How the device smooths it is not stated. |
| `sample.cadence` | **Cadence.** Cadence with its fraction, if there is one. | `core_activity_samples.cadence_rpm` | rpm | direct | `original_file.samples.cadence` (rpm), fit_scale<br>`original_file.samples.fractional_cadence` (rpm), fit_fraction | finite, not negative | documented | Not steps per minute. For running laps the profile says strides per minute, which would be half the steps. For samples it only says rpm. |
| `sample.power` | **Power.** Power as recorded. | `core_activity_samples.power_w` | W | direct | `original_file.samples.power` (W), fit_scale | finite, not negative | documented | Running and cycling power are different estimates. |
| `sample.distance` | **Distance.** Distance from the start of the recording. | `core_activity_samples.distance_m` | m | direct | `original_file.samples.distance` (m), fit_scale | finite, not negative | documented | Cumulative. Never calculated from speed. |
| `sample.elevation` | **Elevation.** Elevation as recorded. | `core_activity_samples.elevation_m` | m | direct | `original_file.samples.enhanced_altitude` (m), fit_scale<br>`original_file.samples.altitude` (m), fit_scale | finite | documented | Two forms of one quantity, as for speed. |

**Raw layer only.**

| Why | Operation | Paths |
|---|---|---|
| Running form in the file's units: mm, ms, mm and percent. No column until an analysis needs one | `original_file` | `samples.vertical_oscillation`, `samples.stance_time`, `samples.step_length`, `samples.vertical_ratio` |
| Distance per cycle in m. Its relation to step length is not stated | `original_file` | `samples.cycle_length16` |
| A running total in W, not energy | `original_file` | `samples.accumulated_power` |
| A code for the kind of movement | `original_file` | `samples.activity_type` |

## activity_laps

One row is one recorded lap of one activity.

| Metric | Meaning | Column | Unit | Origin | Sources | Checks | Evidence | Limits |
|---|---|---|---|---|---|---|---|---|
| `lap.start` | **Start.** When the lap started, in milliseconds from the recording's time base. | `core_activity_laps.start_offset_ms` | ms | direct | `original_file.laps.start_time` (s since 1989-12-31 UTC), fit_time | finite, whole | documented | Whole seconds in the file. The lap ends at its start plus its elapsed time. |
| `lap.elapsed` | **Elapsed time.** Duration of the lap with pauses. | `core_activity_laps.elapsed_s` | s | device aggregate | `original_file.laps.total_elapsed_time` (s), fit_scale | finite, not negative | documented | - |
| `lap.timer` | **Timer time.** Duration of the lap without pauses. | `core_activity_laps.timer_s` | s | device aggregate | `original_file.laps.total_timer_time` (s), fit_scale | finite, not negative | documented | - |
| `lap.distance` | **Distance.** Distance of the lap. | `core_activity_laps.distance_m` | m | device aggregate | `original_file.laps.total_distance` (m), fit_scale | finite, not negative | documented | The device's own summary. Not compared with the samples or with the activity's other summaries. |
| `lap.avg_hr` | **Average heart rate.** Average heart rate of the lap. | `core_activity_laps.avg_hr_bpm` | bpm | device aggregate | `original_file.laps.avg_heart_rate` (bpm), fit_scale | finite, positive | documented | The device's own summary. Not compared with the samples or with the activity's other summaries. |
| `lap.avg_speed` | **Average speed.** Average speed of the lap. | `core_activity_laps.avg_speed_mps` | m/s | device aggregate | `original_file.laps.enhanced_avg_speed` (m/s), fit_scale<br>`original_file.laps.avg_speed` (m/s), fit_scale | finite, not negative | documented | Two forms of one quantity, as for samples. Whether pauses count is not stated. |
| `lap.avg_cadence` | **Average cadence.** Average cadence of the lap with its fraction, if there is one. | `core_activity_laps.avg_cadence_rpm` | rpm | device aggregate | `original_file.laps.avg_cadence` (rpm), fit_scale<br>`original_file.laps.avg_fractional_cadence` (rpm), fit_fraction | finite, not negative | documented | Not steps per minute. For running laps the profile says strides per minute, which would be half the steps. For samples it only says rpm. |
| `lap.avg_power` | **Average power.** Average power of the lap. | `core_activity_laps.avg_power_w` | W | device aggregate | `original_file.laps.avg_power` (W), fit_scale | finite, not negative | documented | The device's own summary. Not compared with the samples or with the activity's other summaries. |
| `lap.elevation_gain` | **Elevation gain.** Total ascent of the lap. | `core_activity_laps.elevation_gain_m` | m | device aggregate | `original_file.laps.total_ascent` (m), fit_scale | finite, not negative | documented | The device's own summary. Not compared with the samples or with the activity's other summaries. |
| `lap.elevation_loss` | **Elevation loss.** Total descent of the lap. | `core_activity_laps.elevation_loss_m` | m | device aggregate | `original_file.laps.total_descent` (m), fit_scale | finite, not negative | documented | The device's own summary. Not compared with the samples or with the activity's other summaries. |
| `lap.trigger` | **Trigger.** What ended the lap. | `core_activity_laps.lap_trigger` | - | direct | `original_file.laps.lap_trigger`, fit_code | - | documented | A code that the profile does not name leaves the value empty. |

**Raw layer only.**

| Why | Operation | Paths |
|---|---|---|
| When the message was written. Never the end of the lap | `original_file` | `laps.timestamp` |
| The device's own maximum. Not the same as the largest sample | `original_file` | `laps.max_heart_rate`, `laps.enhanced_max_speed`, `laps.max_speed`, `laps.max_power` |
| Estimates by the device in W and kcal, method not stated | `original_file` | `laps.normalized_power`, `laps.total_calories` |
| Averages of running form in the units of the samples | `original_file` | `laps.avg_vertical_oscillation`, `laps.avg_stance_time`, `laps.avg_vertical_ratio`, `laps.avg_step_length` |

## activity_timer_events

One row is one start or stop of the timer.

**Raw layer only.**

| Why | Operation | Paths |
|---|---|---|
| Shows which gaps between samples were pauses | `original_file` | `timer_events.timestamp`, `timer_events.event`, `timer_events.event_type` |

## Activity types

Any other key becomes `unknown` and keeps its source key.

| Garmin's key | Superset's type |
|---|---|
| `running` | `running` |
| `trail_running` | `running` |
| `cycling` | `cycling` |
| `road_cycling` | `cycling` |
