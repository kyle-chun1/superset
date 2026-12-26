# API

[`contracts/openapi.yaml`](../contracts/openapi.yaml) is authoritative. Tests compare the
backend's responses and routes with it, and the frontend's types are generated from it.

## Conventions

- Paths start with `/api/v1`. Responses are JSON and are never cached.
- Errors have one shape and never contain internal details, which go to the server log:

  ```json
  { "error": { "code": "not_found", "message": "The requested resource does not exist." } }
  ```

- Codes: `not_found` (404), `method_not_allowed` (405), `internal_error` (500).
- There is no authentication yet, so the server accepts only loopback addresses.

## GET /api/v1/health

| Status | Body | Meaning |
|---|---|---|
| 200 | `{"status":"ok","database":"ok"}` | The database opens, belongs to this environment and has every migration |
| 503 | `{"status":"unavailable","database":"unavailable"}` | The API runs but the database fails one of those checks |

The check opens the database on every call. A missing file is reported and never recreated.
