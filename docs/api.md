# API

[`contracts/openapi.yaml`](../contracts/openapi.yaml) is authoritative. Tests compare the
backend's responses and routes with it, and the frontend's types are generated from it.

## Conventions

- Paths start with `/api/v1`. Responses are JSON and are never cached.
- Errors have one shape and never contain internal details, which go to the server log:

  ```json
  { "error": { "code": "not_found", "message": "The requested resource does not exist." } }
  ```

- Codes: `forbidden` (403, a host or origin that is not Superset's own), `not_found` (404), `method_not_allowed` (405), `internal_error` (500).
- There is no authentication yet, so the server accepts only loopback addresses.

## GET /api/v1/health

| Status | Body | Meaning |
|---|---|---|
| 200 | `{"status":"ok","database":"ok"}` | The database opens, belongs to this environment and has every migration |
| 503 | `{"status":"unavailable","database":"unavailable"}` | The API runs but the database fails one of those checks |

The check opens the database on every call. A missing file is reported and never recreated.

## GET /api/v1/integrations/garmin/status

Always 200, for example `{"status":"disabled","live_verified":false}`.

| `status` | Meaning |
|---|---|
| `disabled` | Turned off, the default |
| `not_configured` | Turned on without a key file |
| `configuration_invalid` | A setting is invalid or the key file is unsafe. The log says which setting |
| `live_unverified` | Set up locally. The application itself has never contacted Garmin. It does not know about the owner's separate [live check](integrations/garmin.md#live-check-owner-only) |

`live_verified` is always `false`. The endpoint looks at settings and file permissions.
It does not read the key, contact Garmin, or return a path.

## GET /api/v1/sync/status

What [synchronization](integrations/synchronization.md) has done, from the database alone. It contacts nobody and changes nothing.
500 with the code `internal_error` if the database cannot be read.

| Field | Meaning |
|---|---|
| `state` | `never_run`, `running`, `finished`, `suspended`, `failed`, `cancelled` or `interrupted`. **`finished` does not mean that everything was read** |
| `reason` | Why it stopped, or what a finished execution could not read. A fixed code |
| `last_success_at` | End of the last execution that read the latest days of every kind of data and had no failure. One for a part of the data does not count |
| `domains` | For each kind of data: days complete, empty, partial, failed and overdue, the newest day read, and whether Garmin refuses it. Days before the newest one can be missing |
| `outdated_interpretations` | Observations that show an earlier version, because the newest data could not be used |
| `backfill` | Progress of the history. `not_configured` without an earliest day |
| `activities`, `recordings`, `work` | Counts by state, and whether Garmin refuses all details or all files |
| `budgets` | What is left of the limits. They are Superset's own |

It contains counts, dates and fixed codes, and no identifier or measurement.
