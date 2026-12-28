# Measurement dictionary, missing values and quarantine

Part of the [database design](../data-model.md).

## Files

```
backend/definitions/
  dictionary/1/activity.json, daily_health.json, …    measurements, by domain
  dictionary/fit/1/recordings.json                    samples and laps
  storage-policy/1/garmin/activity_list.json, …       what may be stored, by operation
  storage-policy/fit/1/original_file.json             what may be stored of an original file
```

- **JSON**, because `jsonlite` is already a runtime dependency. YAML is easier to comment, but it would add a
  dependency and can turn words such as `no` into values. Notes have a field of their own.
- A folder is one version. **A version that has processed real data is never edited.** A test compares its hash,
  as with applied migrations. A change is a new folder.
- [Measurements](measurements.md) is generated from the files by `make measurements`, and a test fails if it is outdated.
- `raw_only` in each file lists the approved paths without a metric, with the reason. A test checks that each of the
  195 paths appears exactly once.
- `activity_types.json` maps Garmin's type keys. Only keys that Garmin's documents name are mapped. Others become `unknown`.

## One entry

An illustration, not a file:

```json
{
  "metric": "activity.stride_length",
  "label": "Stride length",
  "definition": "Garmin's average stride length for the whole activity. How it is averaged is not stated.",
  "domain": "activity",
  "column": "core_running_activities.avg_stride_length_m",
  "unit_of_observation": "one activity",
  "origin": "device_aggregate",
  "canonical": { "type": "real", "unit": "m" },
  "sources": [
    { "operation": "activity_detail", "path": "summaryDTO.strideLength",
      "type": "number", "unit": "cm", "conversion": "cm_to_m" },
    { "operation": "activity_list", "path": "avgStrideLength",
      "type": "number", "unit": "cm", "conversion": "cm_to_m", "same_as_first": "documented" }
  ],
  "validation": ["finite", "not_negative"],
  "expected": false,
  "evidence": { "level": "A", "reference": "Garmin OpenAPI 1.0.0" },
  "status": "documented",
  "limitations": "Not the same as avgStepLength, which is a step and in metres."
}
```

| Field | Allowed values |
|---|---|
| `origin` | `direct` observation, `device_aggregate`, `provider_estimate`, `manual`, `derived` by Superset |
| `status` | `unresolved`, `documented`, `verified` |
| `conversion`, `validation` | Names from a fixed list in R. Never code or a formula |
| `expected` | Whether a missing value deserves a status row |

These map to the approved provenance labels: `direct` is measured, `manual` is self-reported, the two in the middle
are device-estimated, and `derived` is deterministically derived. Model estimates and forecasts belong to the
analytical layer.

## Admission

1. `unresolved` metrics have no canonical column. The value stays in the raw layer.
2. `documented` metrics may be stored in canonical units, and stay marked as documented only.
3. `verified` needs evidence level E: a value compared with Garmin's own display by the owner, or an
   equally strong source.

**Checks, in the tests:** unique names, known units, conversions and rules, a real column for each metric, every
path present in the storage allowlist, matching source unit and conversion, and no column without an entry.

Changing a meaning, unit or conversion always needs a new metric name or a new dictionary version with
reprocessing. Existing versions of observations keep the dictionary version they were made with.

## Units

Canonical units are in the [data model](../data-model.md#units). Rules:

- Convert once, at normalization, with full precision. Round only for display.
- No unit is taken from a similar name. Each source path has its own unit and evidence.
- **Pace is not stored.** It is calculated from a stated distance and duration.
- **Provider scales** (stress, Body Battery) keep the provider's number with the unit `garmin_scale`. They are
  never combined into a score.

| Easily confused | Difference |
|---|---|
| `strideLength`, `avgStrideLength` and `avgStepLength` | Stride in cm, step in m |
| Running cadence and cycling cadence | Steps per minute and turns per minute |
| `maxDoubleCadence`, `maxRunningCadenceInStepsPerMinute` | Relation not stated |
| Average, moving and grade-adjusted speed | Three quantities |
| `duration`, `movingDuration`, `elapsedDuration` | Three quantities. Treatment of pauses not stated |
| Activity, resting and daily energy | They overlap. Never added |
| `intensityMinutes.goal` | Weekly, inside a daily record |
| Nightly and weekly HRV | One night, and a 7-day average |
| Resting heart rate and the day's minimum | The first can silently be the second |

**Unresolved units:** daily energy, respiration, HRV, VO₂ max, training load and effect, vertical ratio, body
fat, body water, muscle and bone mass, and the start and end of sleep. M2.3 deferred each one: the
[list](measurements.md) says what evidence is needed.

## Missing values

A missing canonical value is `NULL`. `core_measurement_status` says why, only for exceptions.

| Case | Status row |
|---|---|
| Observed, including a real zero | None |
| Field not in the source, and that is ordinary | None. `NULL` without a row means "the source did not have it" |
| Field not in the source, but the dictionary expects it | `absent` |
| Source sent `null` | `source_null` |
| Value failed a check | `invalid` |
| Unit, meaning or source disagreement open | `unresolved` |
| Metric cannot apply, by a rule in the dictionary | `not_applicable` |
| Evidence does not allow a choice | `unknown` |

- No reason is invented. Without evidence it is `unknown`.
- `unresolved` rows are written when a specific value cannot be used, such as a disagreement. A metric that is
  unresolved for everyone is stated once, in the dictionary.
- Ordinary absence has no row, because each activity lacks many fields and rows for all would bury the
  exceptions.
- **A missing record is not a missing value.** A day without a daily record has no row at all. Whether it was
  looked for can be answered from complete batches that cover the date. An empty answer for one kind of data
  says nothing about the others.
- Imputation exists only in the analytical layer.

**Danger found in testing:** RSQLite stores `NaN` as `NULL` silently. The code must refuse `NaN` before writing,
or a calculation error would look like a field Garmin did not send.

Samples and laps have no status rows. A missing value is `NULL` and never zero, and the block keeps the
[exact reason](fit-recordings.md#storage-policy-for-fit-version-1) for each row.

**As built:** `not_applicable` has one rule: a REM time of zero from a device that cannot detect REM sleep. No rule
produces `unknown` yet. A running measurement of another sport has no row,
because that activity has no running extension.

## Quarantine

Privacy filtering always comes first. Quarantine holds only what may be stored anyway.

| Problem | Level | Result |
|---|---|---|
| Wrong type, negative duration, not finite | Field | Other fields are normalized. The value is `NULL` and `invalid` |
| Unit or meaning unresolved | Field | Same, `unresolved` |
| No identity, or conflicting identity | Record | Not normalized |
| Required date or time missing or impossible | Record | Not normalized |
| Not an object, repeated names, too deep or large | Record | Not normalized. Only the identity and problem are saved |
| Unusual but possible, such as a very long run | None | An ordinary value. Outliers belong to statistics |

`raw_validations` gives each revision one of `valid`, `partial` or `quarantined` for each set of rules.
Issues are fixed codes with an allowlisted path. Text from a provider is never saved.

**A wrong type in an allowed field.** The allowlist permits a type as well as a path. An object where
a number was allowed could contain anything, so it is not stored and only the issue `type` is. One exception is
kept as sent, because it is harmless and can be repaired later: a number written as text, of at most 32
characters. **Consequence:** an unexpected type cannot be reprocessed later from storage. It must be read again.

**Reprocessing** runs new rules over stored revisions, adds a validation row and leaves the old one. The same
rules on the same revision always give the same result.
