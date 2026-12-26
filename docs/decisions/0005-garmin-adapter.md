# 5. Garmin adapter

**Status:** Accepted by the owner, December 26, 2026

**Context.** Superset gains its first credential and its first outside requests. The real
service has not been tried, so its behavior is known only from documentation.

**Decision.**

- **Credential.** A file outside the repository, readable only by its owner, read when a token
  is needed. No environment variable holds the key, because those are easily printed and
  inherited.
- **Token.** Kept in memory only. It is renewed an hour before 24 hours pass. The token's own
  expiry claim is not verified, so it can shorten that time and never extend it. A refused key
  is not tried again until the file changes.
- **Destination.** One fixed HTTPS host, with no setting for it. Redirects are not followed.
- **Injection.** Only the function that performs one HTTP request is replaced in tests. The
  rest of the code under test is real. That function is tested against a local server.
- **Retries.** Reads get three attempts within 90 seconds, for network errors, timeouts, 429,
  502, 503 and 504. The token request is never repeated, because its safety is undocumented.
  A longer `Retry-After` is reported and not waited for. A 401 allows one new token and one
  replay, which has its own 90 seconds.
- **Validation.** A response with the wrong shape is an error. A single bad record is kept and
  marked invalid. Unknown fields are kept. Nothing is converted or filled in.
- **Ranges.** A range beyond the documented limit is refused and not split, because the exact
  bounds have not been observed.
- **Record.** A plain list with source, identity, three separate times, payload, validation and
  provenance. It is not a database schema.
- **Location and identity** are removed by default.

**Consequences.** Adding an operation is one entry in a table and a few tests. If a real
response differs, the live check shows it as an error or issue. The retry and size limits are
choices made without live evidence and may need tuning.

**Also decided by the owner, for M2.** Keep private activity names and descriptions. Do not keep
GPS by default. Exclude the owner's profile and other people's comments and likes. Investigate
original activity files and FIT decoding first. Invalid records must never enter statistics
silently. None of this allows storage before M2.

**Added packages:** httr2 (approved HTTP client, brings openssl, askpass and sys). callr,
processx and httpuv were already installed through others and are now declared for tests.
