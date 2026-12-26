# Synthetic Garmin responses

Every value here is invented. Nothing came from a Garmin account, a device or another
person's data. Dates are in 2030, names say SYNTHETIC, and the coordinates are arbitrary.

Field names and types follow Garmin's OpenAPI document 1.0.0, read on 2026-12-26. Real
responses have never been seen, so everything below remains to be confirmed in M1.3.

| File | Garmin schema | What it covers |
|---|---|---|
| `activities_page_1.json` | array of `SummarizedActivityDTO` | An identifier above 2^53, location and identity fields to withhold, a null, missing fields, and one invented extra field, `undocumentedFutureField` |
| `activities_page_2.json` | array of `SummarizedActivityDTO` | A record repeated from page 1, and an activity whose UTC date is the day after its local date |
| `activity_detail.json` | `ActivitySummaryDTO` | Nested summary, time zone, last update, and nested fields to withhold |
| `sleep_daily.json` | array of `DailySleepDTO` | A full night, and a day with only nulls |
| `hrv_daily.json` | `HrvDailySummaryDTO` | A day missing between two others, and a null average |
| `daily_summary.json` | `ApiDocumentListUserDailySummaryV2DTO` | A null group, and a real zero that must stay zero |
| `weight.json` | array of `DateWeightDTO` | Two measurements on one date, and a null |

Most documented fields are left out. Error responses, malformed bodies and the token
exchange are built inside the tests, with credentials that are plainly fake.
