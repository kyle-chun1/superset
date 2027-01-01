# Garmin Personal API

**Status: all six operations succeeded in the owner's live check, and real activities, one activity
detail and daily summaries passed the adapter's checks. Sleep, HRV and weight answered without
records.** Only the owner contacts Garmin. The evidence, observed fields, units and open questions
are in [Garmin capabilities](garmin-capabilities.md).

## Sources

All read on 2026-12-26. The Personal API page and its FAQ were read again on 2026-12-31: nothing relevant had changed.

| Source | Used for |
|---|---|
| [Personal API page](https://developer.garmin.com/gc-developer-program/personal/personal-api/) | Token endpoint, key creation |
| [Personal API FAQ](https://developer.garmin.com/gc-developer-program/personal/personal-faq/) | Token and key lifetimes, permitted use, rate limits |
| [Support article](https://support.garmin.com/en-US/?faq=HfTwLfw1Gn2A7WS1GdAMH8) | Key creation steps, consistent with the FAQ |
| [OpenAPI document 1.0.0](https://developer.garmin.com/gc-developer-program/personal/swagger-docs/) | Routes, parameters, schemas. 28 routes, 112 schemas |
| [Garmin's Python client](https://github.com/garmin/connect-personal-api-python), commit `958ef588` | Token format, headers, date bounds. The FAQ sends developers to Garmin's GitHub account |
| [Terms of Use](https://www.garmin.com/en-US/legal/terms-of-use/), effective April 1, 2026 | General terms |

Labels: **Documented** is stated in a page, the FAQ or the OpenAPI document. **Client** is
known only from Garmin's Python client. **Inferred** follows from a schema. **Unknown** is
not stated anywhere and needs a live check.

## Authentication

| Fact | Basis |
|---|---|
| `POST https://personal.connectapi.garmin.com/personalapitoken-service/personal-api/personal-api-key/token` | Documented |
| Header `Authorization: ApiKey <key>`, no body | Documented |
| The response body is the token as plain text, not JSON | Client |
| Data requests send `Authorization: Bearer <token>` and `Accept: application/json` | Client. The FAQ says OAuth2 access token |
| A token lasts 24 hours or until the key expires, whichever is first | Documented |
| The token is a JWT whose `exp` claim gives its expiry | Client |
| No refresh tokens | Documented |
| Keys last 30, 90, 180 or 365 days, are shown once, and can be deleted | Documented |
| Deleting a key ends its tokens | Documented |
| Status code for an invalid or expired key | Unknown. 401 and 403 are both treated as a refused key |
| Hosts: `personal.connectapi.garmin.com` and `personal.connectapi.garmin.cn` | Documented. Only the first is used |

The OpenAPI document does not describe the token endpoint or any security scheme.

## Limits and errors

| Topic | Finding |
|---|---|
| Rate limits | They exist and can change. No number is published, and 429 is not in the OpenAPI document. Applications should handle such answers and ask less often |
| A report of another user | One person wrote [in Garmin's forum](https://forums.garmin.com/developer/fit-sdk/f/discussion/448263/personal-api-request-for-batched-reads-graphql-or-a-multi-metric-daily-endpoint) in late 2026 that the answer 429 came after about 47 requests in one day. **Not official, not confirmed, and no answer from Garmin.** It means that the real limit may be below superset's own ceiling for a day. The first 429 stops a live stage |
| `Retry-After` | Unknown. Both standard forms are supported |
| Suspension of access | The FAQ does not say when Garmin would block a key or for how long |
| Errors | 400, 401, 403, 404 and 500 are documented for some routes, without a body format |
| No data | 204 for HRV, an empty list for activities. Unknown elsewhere |
| Null fields | Almost never marked. Any field except the few required ones may be missing or null |
| Extra fields | The FAQ says attributes may change, so unknown fields are accepted |
| History | How far back data goes is unknown |

## Terms

- Permitted: personal, non-commercial use of one's own data, including derived metrics,
  recommendations and long-term private storage (FAQ).
- The user is responsible for security and retention. No retention period is imposed (FAQ).
- The general Terms of Use also forbid commercial use, sharing credentials, and access by
  means Garmin does not provide.
- **Supplemental Terms for Personal API Access:** the FAQ names them, but no public copy was found,
  so the implementation agent has not read them. Garmin shows terms during key creation.
- **Owner's confirmation, December 2026:** the owner has reviewed the general and the supplemental API
  terms, states that superset's intended use complies, and found no additional relevant restriction. This is the
  owner's statement and not an independent review. See
  [M1.3 progress](../milestones/m1.3-progress.md#final-acceptance).

## Routes

"Built" means implemented and tested with synthetic responses. All six built operations also
succeeded live. No deferred route has been tried.
All routes are GET and need a token. Dates are local calendar dates written `YYYY-MM-DD`.

| Operation | Route | Range | Status |
|---|---|---|---|
| `activity_list` | `/activitylist-service/activities/search/activities` | None documented | Built |
| `activity_detail` | `/activity-service/activity/{activityId}` | One activity | Built |
| `sleep_daily` | `/sleep-service/sleep/dailySleepSummariesByDate` | 31 days | Built |
| `hrv_daily` | `/hrv-service/hrv/daily/{fromDate}/{toDate}` | None documented. Limited here to 28 | Built |
| `daily_summary` | `/usersummary-service/v2/dailysummaries` | 1 year. Limited here to 365 days | Built |
| `weight` | `/weight-service/weight/all/{startDate}/{endDate}` | 364 days | Built |
| | `/metrics-service/metrics/maxmet/daily/{startDate}/{endDate}` (VO₂ max) | None documented | Deferred |
| | `/wellness-service/wellness/dailyHeartRate` (samples in a day) | One day | Deferred |
| | `/hrv-service/hrv/{calendarDate}` (readings in a night) | One day | Deferred |
| | `/sleep-service/sleep/dailySleep` | One day | Deferred, same schema as the range |
| | `/biometric-service/heartRateZones/v2` | None | Deferred |
| | `/usersummary-service/stats/stress/daily/…`, `/stats/steps/daily/…` | 28 days | Deferred, covered by `daily_summary` |
| | `/usersummary-service/usersummary/daily` | One day | Deferred, covered by `daily_summary` |
| | `/weight-service/weight/range/…`, `/goal-service/goal/user/effective/weightgoal/…` | None documented | Deferred |
| | `/activity-service/activity/{activityId}/workouts`, `/activityTypes/simple` | None | Deferred |
| | `/download-service/files/activity/{activityId}` (original file) | One activity | Deferred, see below |
| | `/wellness-service/wellness/bodyBattery/reports/daily` | 31 days | Deferred |
| | `/wellnessactivity-service/activity/summary/range/…` | None documented | Deferred |
| | Nutrition logs, hydration, SpO₂, fitness age | Various | Not planned |
| | Women's health (2 routes), user profile settings | Various | Excluded from superset |

**Laps and samples:** no route returns laps or a time series for an activity. The schemas have
a lap count and split summaries only. Laps and samples would have to come from the original
file.

**Original files:** documented as `application/x-zip-compressed`. The file inside, its format
and its size are not documented. Files can contain full GPS tracks.

### Paging of activities

`start` is a zero-based offset and `limit` defaults to 99. Neither a maximum `limit` nor a
total count is documented. An empty list for no results is documented, so reading ends only at
an empty page. A short page is not proof, because a server may cap the page size.

Requests ask for the oldest first, so an upload during a read does not shift later pages. An
activity deleted during a read could still shift one past the reader, which cannot be
detected. M2 should overlap its date ranges.

`startDate` and `endDate` are inclusive and use the activity's local start time (documented).
For HRV, sleep and daily summaries, inclusive ends come from the client. Whether "31 days"
counts both ends is unknown, so the stricter reading is used.

## Metrics and fields

"Conditional" depends on the device or activity. Any field can be missing. Types and units are from
the OpenAPI document. Which fields real records had is in
[Garmin capabilities](garmin-capabilities.md#fields-seen-in-real-records).

| superset metric | Operation | Field | Type, unit | Nature | Availability |
|---|---|---|---|---|---|
| Activity identity | `activity_list` | `activityId` | int64 | Identifier | Documented |
| Start | `activity_list` | `startTimeGMT`, `startTimeLocal` | text, no zone | Measured | Documented |
| Time zone | `activity_detail` | `timeZoneUnitDTO.timeZone` | IANA name | Reported | Documented |
| Distance | `activity_list` | `distance` | double, m | Device-estimated | Documented |
| Duration | `activity_list` | `duration`, `movingDuration`, `elapsedDuration` | double, s | Measured | Documented |
| Speed, for pace | `activity_list` | `averageSpeed` | double, m/s | Derived by Garmin | Documented |
| Elevation gain | `activity_list` | `elevationGain` | double, m | Device-estimated | Documented |
| Running cadence | `activity_list` | `averageRunningCadenceInStepsPerMinute` | double, steps/min | Device-estimated | Conditional |
| Activity heart rate | `activity_list` | `averageHR`, `maxHR` | double, bpm | Measured by sensor | Conditional |
| Energy | `activity_list` | `calories` | double, kcal | Device-estimated | Documented |
| VO₂ max | `activity_list` | `vO2MaxValue` | double, unit not stated | Device-estimated | Conditional |
| VO₂ max by day | deferred | `generic.vo2MaxPreciseValue` | double, unit not stated | Device-estimated | Documented |
| Lap count | `activity_list` | `lapCount` | int32 | Measured | Documented |
| Laps, samples | none | none | | | Not exposed |
| Resting heart rate | `daily_summary` | `heartRate.restingValue` | int32, bpm | Device-estimated | Documented, see below |
| Steps | `daily_summary` | `movement.steps.value` | int32 | Device-estimated | Documented |
| Daily energy | `daily_summary` | `calories.burnedTotal`, `burnedActive`, `burnedResting` | int32, unit "calories" | Device-estimated | Documented |
| Intensity | `daily_summary` | `intensityMinutes.moderate`, `vigorous` | int32, min | Device-estimated | Documented |
| Stress | `daily_summary` | `stress.avgLevel` | int32, 0 to 100 | Device-estimated | Conditional |
| Sleep duration | `sleep_daily` | `sleepTimeSeconds` | int32, s, no naps | Device-estimated | Documented |
| Sleep stages | `sleep_daily` | `deepSleepSeconds`, `lightSleepSeconds`, `remSleepSeconds`, `awakeSleepSeconds` | int32, s | Device-estimated | Conditional |
| HRV | `hrv_daily` | `lastNightAvg`, `weeklyAvg` | int32, unit not stated | Device-estimated | Conditional |
| Weight | `weight` | `weight` | double, kg | Measured or typed in | Documented |
| Body composition | `weight` | `bodyFat`, `bodyWater`, `boneMass`, `muscleMass` | units not stated | Device-estimated | Conditional |

"Nature" is this project's reading, not Garmin's wording, except where a schema says so.

### Known ambiguities

- **Resting heart rate** falls back to the day's minimum when no resting value exists. The
  response does not say when that happened, so the two cannot be told apart.
- **Sleep start and end** are typed as `date-time` but described as milliseconds. They are kept
  in the payload and not interpreted.
- **HRV** has no stated unit or method. Milliseconds would be a guess.
- **VO₂ max** schemas give no unit.
- **Body composition** units are missing, and bone and muscle mass are integers.
- **Weight** does not say whether a value was typed in or measured.
- **Energy units differ** between the list and detail schemas for some fields, such as
  `caloriesEstimated`, which are not used.
- **Identity:** sleep has an undescribed `id`, daily summaries have a `uuid`, and HRV and weight
  have neither. Whether `id` and `uuid` stay the same after an update is unknown.

## Location and personal fields

Garmin's responses include start and end coordinates, a place name, the owner's name and
profile, and other people's comments and likes. The adapter removes these at any depth before
returning a record, and lists the names of the removed fields.

This is not complete location privacy. Garmin receives the request as usual, activity names can
contain a town, and descriptions can say anything. The owner decided to keep names and descriptions
in M2, and not GPS. Device identifiers and fields Garmin has not documented are still in the records
and must be settled [before storage](garmin-capabilities.md#privacy-findings).

## Set up a key (owner only, M1.3)

Never paste the key into a chat, an issue, a command line or `.env`.

1. Read Garmin's terms at <https://connect.garmin.com/app/settings/personalApiToken>, then
   create a key there. A short expiry, such as 30 days, is enough for the check.
2. Create a private folder and an empty file for it:

   ```bash
   install -d -m 700 ~/.config/superset
   ```

   ```bash
   install -m 600 /dev/null ~/.config/superset/garmin-api-key
   ```

3. Open the file in a text editor, paste the key, and save.
4. In `.env`, set `SUPERSET_GARMIN_ENABLED=true` and `SUPERSET_GARMIN_API_KEY_FILE` to the
   file's absolute path.

A key file is refused if it is a link, is readable by others, belongs to another user, is in a
folder others can write to, or is inside this repository.

## Live check (owner only)

**Switched off since M2.6.** Its requests are outside of the [stages](synchronization.md#stages-of-the-first-live-use), so this
version refuses `--live`. The rest of this section describes what it did.

An agent, a test or CI must never run this against Garmin. Everything in this section is tested
with synthetic answers. From `backend/`, in the owner's own terminal:

| Command | Covers |
|---|---|
| `Rscript garmin_check.R --help` | Nothing. It reads no settings and contacts nobody |
| `Rscript garmin_check.R --live` | Today and the 6 days before it |
| `Rscript garmin_check.R --live --from YYYY-MM-DD --to YYYY-MM-DD` | A chosen past range |

**Dates** are local calendar dates, and both ends are included. "Today" is the date in the time
zone of the computer. They are passed to Garmin unchanged and are not UTC times.

- `--from` and `--to` are needed together, each exactly once, as real dates.
- The range is 1 to 7 days and cannot end in the future. Longer ranges are refused, not split or
  shortened. **The 7 days are this project's safety limit, not Garmin's.**
- Anything else on the command line is refused, with a message that does not repeat it.
- All of this is checked before settings, the key or the network are used.

### Requests

| Limit | Value |
|---|---|
| Kinds of data | 6 |
| Reads | 7 at most: 2 pages of 5 activities, 1 activity, and 1 for each kind of health data |
| Attempts per read | 3 for temporary failures. A rejected token allows one new token and 3 more |
| Data requests on the wire | 42 at most, if every read fails in every way that is retried |
| Token requests | 2 per read at most, so 14. Normally 1. Each is sent once and never retried |
| Time | 30 s per attempt by default. 90 s for the attempts of a read, and 90 s more after a new token |

There is no limit on the whole run besides these. With default settings the worst case is about
28 minutes. A normal run needs 1 token request and up to 7 reads.

**Activity detail** is read for one activity: the first, oldest first, that has a usable
identifier and lies inside the range. It cannot be chosen. More than 5 activities in the range
always give an incomplete list, because reading ends after two pages.

### Report

A JSON list with one entry for each of the six kinds of data, always in the same order.

| Field | Meaning |
|---|---|
| `operation` | The kind of data |
| `outcome` | `ok`, `skipped`, or the kind of failure |
| `reason` | Why it was skipped or incomplete, otherwise null |
| `http_status` | Status of the last answer. 204 means "no data". Null if there was no answer |
| `complete` | Whether everything in the range was read |
| `records`, `valid_records`, `invalid_records` | Counts. Invalid records are never counted as valid |
| `issues` | Which checked field was missing or had the wrong type, and how often |
| `withheld` | Documented location and identity fields that were removed |
| `missing` | Checked fields that were absent, and from how many records |
| `fields` | Each documented field, with its types and counts. `null` counts as a type |

How to read an entry:

| Case | Looks like |
|---|---|
| Not attempted | `skipped`, status null, and a `reason` |
| Attempted, empty | `ok` with 0 records. This says nothing about how real records look |
| Attempted, with data | `ok` with 1 or more `valid_records` |
| Attempted, with bad records | `ok` with 1 or more `invalid_records`, explained in `issues` |
| Attempted, incomplete | `complete` is false, and `reason` is `page_limit`, `no_progress` or `interrupted` |
| Attempted, failed | The failure, such as `not_found` |

Reasons for skipping: `no_activity_records`, `no_valid_activity_identifier`,
`activity_list_failed` and `stopped_after_failure`.

**Privacy.** The report has no measurement, date, name, identifier, message from Garmin, key or
path. A field name is printed only if it is in Garmin's OpenAPI document, because any other name
could itself be private text. Others are counted as `(undocumented)`, under the name of their
parent. Their real names cannot be learned from the report. Lists are described by their first
element, and nesting beyond four levels is not described.

### Exit status

| Status | Meaning |
|---|---|
| 0 | The check finished. Records can still be absent or invalid. Also `--help` |
| 1 | No report: bad arguments, bad settings, integration off, test run, or an unexpected error |
| 2 | A report was printed, and an operation failed or was incomplete |

A key problem found when the first token is needed gives status 2 and appears in the report.

### Stop conditions

| Problem | Effect |
|---|---|
| Key missing, unsafe or refused, or rate limit reached | The run ends. The rest is `skipped` |
| Permission refused (403), not found, bad answer, timeout, server error | Only that kind of data |

**Do not run it again** after `authentication_failed`, `authorization_denied` or `rate_limited`,
or if anything personal appears. Delete the key on Garmin's site if it may have been exposed.

### Results

**Owner-reported**, December 2026. The default week had no records. A past week had two activities,
one activity detail and two daily summaries, all valid, and no sleep, HRV or weight. See
[M1.3 progress](../milestones/m1.3-progress.md).

### Before another check

None is needed for M1.3. If the owner wants one later: update `main`, check that `git status` is
clean, run it once, and read the output before sharing it. Share only the JSON report, never the
key, `.env`, or anything from Garmin's site.

### M1.3 checklist

- [x] Owner reviewed the general and supplemental terms (owner's statement, December 26, 2026)
- [x] Owner stated that the use complies, and found no additional relevant restriction
- [x] Account can create a key, and the key file is accepted (owner-reported)
- [x] Token exchange works, and the body is plain text (follows from successful reads, because any
      other body is refused)
- [x] Activity list and one activity detail work
- [x] Daily summary works. Sleep, HRV and weight answer, without records
- [x] No key, token or measurement in the output (owner-reported summary) or in Git

Deferred by the owner and **not verified**: real sleep, HRV and weight records, sleep time format,
HRV and body composition units, days without data among real records, the largest `limit`, exact
range ends, and paging at scale. See the [roadmap](../roadmap.md#accepted-deferrals).
