# Synthetic Garmin responses

Every value here is invented. Nothing came from a Garmin account, a device or another
person's data. Dates are in 2028 or 2030, names say SYNTHETIC, and the coordinates are arbitrary.

Field names and types follow Garmin's OpenAPI document 1.0.0, read on 2026-12-26. They
are not based on the owner's live check. What that check showed is in
`docs/integrations/garmin-capabilities.md`.

| File | Garmin schema | What it covers |
|---|---|---|
| `activities_page_1.json` | array of `SummarizedActivityDTO` | An identifier above 2^53, location and identity fields to withhold, a null, missing fields, and one invented extra field, `undocumentedFutureField` |
| `activities_page_2.json` | array of `SummarizedActivityDTO` | A record repeated from page 1, and an activity whose UTC date is the day after its local date |
| `activity_detail.json` | `ActivitySummaryDTO` | Nested summary, time zone, last update, and nested fields to withhold |
| `sleep_daily.json` | array of `DailySleepDTO` | A full night, and a day with only nulls |
| `hrv_daily.json` | `HrvDailySummaryDTO` | A day missing between two others, and a null average |
| `daily_summary.json` | `ApiDocumentListUserDailySummaryV2DTO` | A null group, and a real zero that must stay zero |
| `historical_activity_list.json` | array of `SummarizedActivityDTO` | An invented week around a leap day: a first record without a usable identifier, an invented long run with a large identifier, a record with a wrong type, and property names that hold private-looking text |
| `historical_activity_detail.json` | `ActivitySummaryDTO` | The same invented long run |
| `historical_sleep.json` | array of `DailySleepDTO` | A night with missing and null fields, a night with a wrong type, and an owner identifier to withhold |
| `weight.json` | array of `DateWeightDTO` | Two measurements on one date, and a null |

Most documented fields are left out. Error responses, malformed bodies and the token
exchange are built inside the tests, with credentials that are plainly fake.
