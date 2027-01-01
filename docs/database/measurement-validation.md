# Validation of measurements

What is known about each measurement, and what would prove it. Fields, units, conversions and limits of each one are in the generated
[list of measurements](measurements.md). This page adds only the status.

**No value has been compared with Garmin's display yet.** Therefore nothing is "validated". A comparison needs a live stage that the owner
has authorized, and agreement with Garmin Connect would confirm the interpretation, not physiological accuracy.

| Status | Meaning |
|---|---|
| Validated | Supported definition with enough confirmation |
| Provisionally supported | Garmin states meaning and unit, but no representative value was compared |
| Unresolved | Not enough evidence for a canonical value |
| Contradictory | Evidence that disagrees |
| Unsupported | Outside of what is approved or possible |

## Status

| Group | Status | What would validate it |
|---|---|---|
| Every measurement marked `documented` in the [list](measurements.md): activities, running, daily health, sleep, HRV, body | Provisionally supported | The owner compares a few values of each kind with Garmin Connect, including one with a pause, a zero and an indoor run |
| Samples and laps of original files: heart rate, speed, distance, elevation, cadence, power | Provisionally supported | Totals worked out from samples, compared with the summary of the same activity, and the display |
| Training load, training effects, VO2 max, vertical ratio, and every other one under "Unresolved" in the list | Unresolved | As the list says for each. They stay in the raw layer without a column |
| Stress of -1 or -2 ([OD-37](open-decisions.md#waiting-for-evidence)) | Unresolved, stored as `invalid` | One real day whose display shows that nothing was measured |
| REM sleep of zero without a statement about the device ([OD-38](open-decisions.md#waiting-for-evidence)) | Unresolved, counts as measured | One real record, then the owner's decision |
| Types of activity without an entry in `activity_types.json` | Unresolved, shown as unknown | The type's own key in an authorized answer. Never the name or the numbers of an activity |
| A file that is longer than its edited activity ([OD-34](open-decisions.md#od-34)) | Unresolved, quarantined | An activity that the owner has edited, read before and after |
| Values that differ between list and detail ([OD-06](open-decisions.md#od-06)) | Unresolved for each pair, never averaged | No change of the rule. How often it happens is counted later from the stored statuses |
| Coordinates, device identifiers, and fields outside of the [approved list](privacy-and-retention.md#storage-allowlist) | Unsupported | - |

## What a live stage may record here

Only general findings: that a definition was confirmed, contradicted or still open, and for how many kinds of cases. Numbers, dates and
shares from the owner's history stay in the owner's private notes, unless the owner approves one example.

A change of a definition is a new version of the dictionary. Old interpretations keep theirs.
