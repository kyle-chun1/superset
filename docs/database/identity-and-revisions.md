# Identity, revisions and provenance

Part of the [database design](../data-model.md). Tables are in the [schema](schema.md).

## Identity

Five things are kept apart: the local source, the provider's record identity, the provider operation, the
internal raw record, and the internal canonical observation.

**Sources** are local names such as `garmin` and `manual`. No Garmin account identifier is stored. The cost
is that Superset cannot notice a change of Garmin account. If that ever happens, the owner declares a new
source, such as `garmin-2`.

**Identity keys** are text with a prefix that says what they rest on:

| Prefix | Rests on | Example (invented) |
|---|---|---|
| `id:` | The provider's identifier | `id:12345678901` |
| `date:` | The local calendar date | `date:2026-01-31` |
| `time:` | The measurement time as the provider sent it, in ms | `time:1769840000000` |
| `new:` | A random UUID made by Superset | `new:…` |
| `unresolved:` | Nothing reliable. Quarantine only | `unresolved:` and a hash of the payload and its problems |

| Operation | Domain | Key | Status |
|---|---|---|---|
| `activity_list`, `activity_detail`, `original_file` | `activity` | `id:` + `activityId` | Proposed. Stability after an edit is unverified |
| `daily_summary` | `daily_health` | `date:` + `calendarDate` | Proposed. `uuid` stays in the payload, because its stability is unknown |
| `sleep_daily` | `sleep` | `date:` + `calendarDate` | Provisional. No real record seen |
| `hrv_daily` | `hrv_daily` | `date:` + `calendarDate` | Provisional. No real record seen |
| `weight` | `body_measurement` | `time:` + `timestampGMT` | Provisional. No real record seen |
| Manual entries | Any | `new:` + UUID | Proposed |

Raw records are unique by source, **operation** and key, so the list, detail and file forms of one activity
stay three raw records. Observations are unique by source, **domain** and key, so both lead to one activity.

**Never merged:** records with equal values but different keys, and records from different sources. A manual
strength session and a watch recording of it are linked, not merged.

**Conflicts.** These are flagged, and nothing is guessed:

| Case | Result |
|---|---|
| No usable identity | Saved under `unresolved:`, quarantined, never canonical |
| Two different records with the same key in one answer | Both saved under `unresolved:`. The existing record is untouched |
| The same record twice in one answer | One retrieval. The repeat is counted |
| Weight whose time was edited at Garmin | Looks like a new measurement. The old one is flagged when a complete read of its date no longer has it |

The hash in an `unresolved:` key only stops the same bad record from being saved again and again. It is not
an identity.

## Revisions

```mermaid
erDiagram
  meta_sources ||--o{ raw_records : "has"
  raw_records ||--|{ raw_record_revisions : "changes over time"
  raw_records |o--|| raw_record_revisions : "current"
  raw_record_revisions ||--|{ raw_retrievals : "seen in"
  meta_ingestion_batches ||--o{ raw_retrievals : "contains"
  raw_record_revisions ||--|{ raw_validations : "checked by"
  raw_validations ||--o{ raw_validation_issues : "found"
  meta_pipeline_versions ||--o{ raw_record_revisions : "rules used"
```

A revision is an **occurrence** of content and not the content itself:

| Retrieved | Compared with the current revision | Saved |
|---|---|---|
| A | None yet | Revision 1, retrieval |
| A | Same | Retrieval only |
| B | Different | Revision 2, retrieval |
| A | Different from B | Revision 3, retrieval |

Hashes therefore have **no** uniqueness constraint. This sequence was tried on the illustrative schema.
An unchanged read stores no payload again. A reversion does, which costs a few KB and is rare, so there is
no separate table for shared content.

**Order.** Superset's own reading order decides what is current. Garmin's `lastUpdateDate` exists only in
the detail form and may not move for every change, so it is kept as evidence and does not decide.

| Case | Rule |
|---|---|
| Read earlier but saved later than the current revision, for example after a slow batch | Marked `late`, except by synchronization, which saves each answer before it asks for the next. It never becomes current. If it equals an existing revision, only a retrieval is added |
| A newer read has an older provider update time | Becomes current and gets the issue `provider_time_regressed` |
| A complete read no longer has the record | Nothing is deleted. "Last seen" shows it. See [deletion](privacy-and-retention.md#deletion) |

**Why did the content change?** `change_cause` answers this. When the privacy policy or serializer has
changed since the current revision, both old and new content are passed through both policies and serialized
the same way. If they are then equal, only the rules changed (`policy` or `serialization`), otherwise the
cause is `provider`. If this cannot be decided, it is `undetermined`. Old policy versions therefore stay in the
repository.

Revision rows are never updated. The only pointer that moves is `raw_records.current_revision_id`, and a
composite foreign key ensures it points to a revision of the same record.

## Deterministic serialization

**Version 1, `superset-json/1`.** The design follows RFC 8785 (JSON Canonicalization Scheme) in spirit, with
fewer cases, because only allowlisted fields reach it. It must be a small function of our own, since
tests showed that `jsonlite` output is unsuitable: it writes at most 15 digits, so different numbers could
get the same hash.

| Question | Rule |
|---|---|
| Object keys | Sorted by bytes. Allowlisted names must be plain ASCII, so locale never matters |
| Arrays | Order kept |
| Encoding | UTF-8, no byte order mark, no whitespace. Text is not normalized |
| Escapes | `\"`, `\\`, `\b`, `\f`, `\n`, `\r`, `\t`, other control characters as `\u00xx`. Nothing else |
| Numbers | The shortest of 15, 16 or 17 significant digits that reads back to the same double. `5` and `5.0` are equal |
| Reading back | With the JSON parser and **not** `as.numeric()`. On this Mac, `as.numeric()` did not restore about 30% of 17-digit numbers exactly |
| Identifiers | The allowlist type `id` always writes text, whatever the size |
| Other integers above 2^53 | Kept as text by the parser and written as text |
| Negative zero | Written as `0` |
| `NaN`, infinity | Refused. The parser turns `1e400` into infinity, so this is checked |
| Null and absent | `null` is written, an absent field is not |
| Empty object and array | `{}` and `[]`, kept apart |
| Repeated names | The whole record is quarantined. The parser keeps both, so the check must look for them. The payload saved keeps only identity |
| Depth and size | Limited. A record beyond the limit is refused |

Built in `R/persistence/json.R`. The parser of `jsonlite` would silently cut text at a null character, replace half of a
surrogate pair, and accept comments. Such an answer is refused before parsing. An identifier written as the number
2^53 is refused too, because the parser returns the same value for a rounded neighbor. From 2^53 + 1 on it returns
exact text.

Limit: a number is kept as a double, as the adapter receives it. Digits beyond that precision in Garmin's
text are already lost.

A new version of the serializer never rewrites old rows. Hashes are compared only within one version.

## Hashing

SHA-256 of the serialized bytes, **after** privacy filtering. The stored text gives the same bytes, so the hash
can be checked at any time. `openssl` provides it, declared as a direct dependency. R 4.4 has no SHA-256 of its own.

**It is checked whenever a stored payload is interpreted**, by `stored_payload()`, and for recordings by `read_manifest()`. SQLite's own
`integrity_check` does not notice a changed text in a well-formed file. If the text and the hash differ:

- The observation is not interpreted (`payload_damaged`). Its last good interpretation stays in use and counts as out of date, and an older revision
  never takes the place of the damaged one. Other observations go on.
- Neither the text nor the hash is ever adjusted. The next read of the same record adds a revision, **also if the content is the same as
  before**, and that one is used. The damaged one stays as evidence. The same holds for damaged samples and laps.
- The cause of that revision is `undetermined`, because the state before it is not known for certain.
- If pages of a window that was interrupted are damaged, the window is read from its start again. Its days are not counted from them.
- A damaged record is no evidence that it has disappeared at Garmin, and the messages never contain content.

Limits: the hash is stored beside the text, so it shows damage and careless edits, not somebody who changes both. Damage is found when a
record is interpreted. A revision that nothing uses any more is not looked at, and neither are columns other than the payload.

A hash detects change and damage. It is not encryption and gives no privacy: someone can guess a value and
compare. Nothing unfiltered is ever hashed for storage.

## Ingestion batches

One batch reads one operation for one window of dates, or a set of single activities.

```mermaid
stateDiagram-v2
  [*] --> running
  running --> complete : everything read and saved
  running --> partial : stopped, some pages saved
  running --> failed : stopped, nothing saved
  running --> cancelled : owner stopped it
  running --> interrupted : found unfinished after a restart
  complete --> [*]
  partial --> [*]
  failed --> [*]
  cancelled --> [*]
  interrupted --> [*]
```

`planned` is left out: planned work is in the [queue](../integrations/synchronization.md), where one item can take several batches. Final states never change. A retry is a new batch.

| Situation | Recorded as |
|---|---|
| Successful and empty | `complete` with 0 records. **Never deletes anything** |
| Paging stopped early | `partial`, with the reason |
| Provider failure | `failed` or `partial`, with the adapter's failure code |
| Invalid records | `complete`. The records are quarantined and counted |
| Record refused by the privacy rules | Counted. Nothing about its content is saved |
| Database failure | Page rolled back, then `failed` or `partial` |

Each page is saved in one short transaction together with the batch counts, the position in the queue and the days it covers.
What is noted as read can therefore never be ahead of saved data. The network is used only between transactions.

A batch is `interrupted` when it is still `running` although its owner is gone. The next synchronization finds and marks it.

## Canonical lineage

```mermaid
erDiagram
  raw_record_revisions ||--o{ core_observation_lineage : "used by"
  core_observation_versions ||--o{ core_observation_lineage : "built from"
  core_observations ||--|{ core_observation_versions : "interpreted as"
  core_observations ||--o| core_activities : "current values"
  core_observations ||--o| core_daily_health : "current values"
  core_observations ||--o{ core_measurement_status : "missing values"
  meta_metrics ||--o{ core_measurement_status : "names"
```

- **Record level for all.** Each version lists the source revisions used. Many to many is supported: list and
  detail feed one activity, and one source revision can feed several observations.
- **Field level by rule.** Which form supplied a field is fixed by the dictionary's precedence for that
  version, so it can be looked up and is not stored for each value. Exceptions have a row in
  `core_measurement_status`.
- **Manual entries** have no raw record in this proposal. Their versions are the original history. A version
  has at least one lineage row, or its source is manual. A rebuild must never drop manual versions.
- **Samples and laps** are not observations of their own and have no versions. Their recording names its
  [revision and rules](fit-recordings.md#revisions-and-rebuilding), from which any earlier state can be calculated.

**Two forms of one activity.** The dictionary lists the paths for each metric in order, detail before list,
and says which paths mean the same.

1. Only one has the value: use it.
2. Both have it, and they are equal after conversion: use it.
3. They disagree: `NULL`, `unresolved`, reason `source_disagreement`. Both values stay in the raw layer. This is the
   owner's decision [OD-06](open-decisions.md#od-06). Synchronization reads the detail again when the list has changed.
4. The dictionary has not confirmed that both mean the same: treat only the first path as the source.

**As built in M2.3**, in `backend/R/normalization/`:

- For each form, the newest revision that arrived in order and is not quarantined is used. A bad new revision
  leaves the last good one in use.
- An observation is interpreted first and then saved in one transaction, which checks that the revisions used are still the
  newest. If not, it starts again, at most three times.
- A new version appears only if the values or statuses differ. The versions and their lineage therefore name the
  revisions that **made** a value, and not every later revision that confirmed it. Those are in `raw_retrievals`.
- If the two forms disagree on the local start time, the start and the date are `NULL` and `unresolved`, like any other
  value. The activity stays, but is not found by date until a later revision resolves it.
- The cause is `rules_changed` only if the new rules give the new result from the old revisions alone. Otherwise it is
  `source_revision`.
- A failure concerns one observation. It is reported, not queued, and running again repeats it safely.

## When canonical data changes

| Event | Effect |
|---|---|
| New source revision | Normalize again. New version only if the result differs |
| New normalization or dictionary version | Reprocess on purpose, in batches. New versions only where results differ |
| Unit becomes established | New dictionary version, then the same. Raw values were kept, so nothing is lost |
| Invalid record becomes readable | New validation row, then normalization |
| Allowlist becomes wider | Old revisions stay without the new field. Only another read can add it |
| Allowlist becomes narrower | See [removing a field](privacy-and-retention.md#removing-a-field) |
| Normalization fails | The last good interpretation stays in use and is shown as outdated. Repairing it needs no request, unless the stored record is [damaged](#hashing) |
| Identity conflict resolved | The record gets its real key, and its observation a new version |

Domain tables hold the current values. `core_observation_versions` keeps a full snapshot of each
interpretation, including the statuses. A statistical run refers to **versions**, never to current rows, so its
inputs can be read exactly as they were, without running old code.

For samples, the snapshot holds the hash and count of the sample block, which stays in the raw layer.

The current rows and the latest snapshot must agree. They are written in one transaction. The tests compare them after each scenario. The
application does not yet do so on stored data, which is part of M2.6.

## Analytical runs

```mermaid
erDiagram
  analytics_model_versions ||--o{ analytics_runs : "defines"
  analytics_runs ||--|{ analytics_run_inputs : "used"
  core_observation_versions ||--o{ analytics_run_inputs : "exact input"
  analytics_runs ||--o{ analytics_results : "produced"
```

Cheap results, such as pace, daily intake, strength volume and simple averages, are calculated when read. Only
expensive ones are saved: fitted models, forecasts, model-based load and uncertainty.

| `validity` | Meaning |
|---|---|
| `current` | Every input is still the current version, and no new data falls in the selection |
| `stale` | An input changed, or new data falls in the selection |
| `historical` | Replaced by a newer run. Kept |
| `invalidated` | An input was deleted. Its results are removed |

A failed run has `status = 'failed'` and no results. Runs are marked stale in the same transaction that changes
an observation. Results are never overwritten.

**Reproducibility** has limits. The run records the seed, R's random generator kinds, R and package versions,
platform and linear algebra library. The same inputs on another platform can still differ in the last digits,
so comparisons need a tolerance that the model states.
