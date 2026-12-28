# Audit reconciliation

An outside audit (Duet, of commit `4670f8a`, before M2.5) reported 10 findings and 7 questions. This report says what holds for the
code after M2.5, what was repaired, and what is left for later. December 28, 2026.

**Nothing contacted Garmin, no credential was read and no real record was used.** All data is synthetic. The audit was evidence, not
instruction: its patches were read and not applied.

## A. Summary

- **Three defects in how stored data is handled were confirmed and repaired** (F01, F02, Q04), and one in the interface (Q06).
- Outdated texts were corrected (F08, F09, Q07).
- One item needs no change with the pinned versions (F10). The other nine need real data, a decision of the owner or a page that does
  not exist yet. Each has a place in the [roadmap](../roadmap.md#operational-and-security-backlog) or the
  [open decisions](../database/open-decisions.md).
- No migration was added or changed. M2.6 is not started and `LIVE_SYNC_AUTHORIZED` is still `FALSE`.

## B. Repository

| Check | Result |
|---|---|
| M2.5 | [Pull request 9](https://github.com/kyle-chun1/superset/pull/9), merged December 28, 2026, head `f2a378c`, merge commit `800bdcb`. The merged tree equals the head |
| CI of `main` at `800bdcb` | Passed |
| Base of this work | `800bdcb92a5b82fb44c1f12c49586ef25c818dd8` |
| Migrations | 0001 to 0005, unchanged |

## C. The 17 findings

"Repaired" has tests that failed before. "Later" means that nothing was built, on purpose.

| ID | Concern | On the code after M2.5 | Result | Limits, and where it goes |
|---|---|---|---|---|
| **F01** | A clock that was ahead keeps later updates out | **Confirmed**, also through the coordinator of M2.5: a run 20 hours ahead, or a jump during a request, made each later change `late` | **Repaired.** In a synchronization the order of reading decides. For any other caller the rule stays, because pages may be saved out of order | The later checks of those days wait as much longer as the clock was ahead |
| **F02** | A stored payload is not compared with its hash | **Confirmed.** A changed distance was interpreted as Garmin's | **Repaired**, see D | Shows damage, not somebody who changes text and hash |
| **F03** | Treadmill and other runs are not runs | Confirmed with an invented key: type `unknown`, no running values, no notice | Later | Real keys in M2.6. Shown beside each running total in M3 |
| **F04** | Time zone tables are not recorded | Confirmed. R reports the version (2024a here), and nothing stores it | Later | OD-35, M2.6 |
| **F05** | Only the code protects history | Confirmed: plain SQL can change a revision. No path in the application does | Later | OD-36 with OD-04, M2.6. F02 now notices a changed payload |
| **F06** | The `Host` header is not checked | Confirmed on a running server: `Host: evil.example` gets status 200. Today's answers hold states, counts and dates | Later | **Required before the first endpoint with personal data**, M3 |
| **F07** | Days that are absent vanish from the chart | Confirmed in the shared chart. The example passes an explicit gap for each day | Later | M3, before a chart shows real data |
| **F08** | Status texts are out of date | Confirmed, partly corrected by M2.5 | **Corrected** in README, roadmap, decision 10, AGENTS, API description and four places of the interface | - |
| **F09** | An integrity check is described that exists only in tests | Confirmed | **Corrected.** The text says who checks what. The table of connection settings was wrong too | Checking stored data is part of M2.6 |
| **F10** | Impossible dates depend on the SQLite version | **Not present with the pinned 3.54.1:** February 29 and 30, April 31, 24:00, 23:60, second 60, other forms and empty text are refused. Leap days are accepted | No change | An older SQLite accepts some. The existing schema tests fail there, and `renv.lock` pins the version |
| **Q01** | Negative stress values | Stored as `invalid`, as designed. Never seen in real data | Later | OD-37 |
| **Q02** | REM of zero without the capability field | Stays a measured zero | Later | OD-38 |
| **Q03** | Exact equality of list and detail | Works as decided in OD-06. No tolerance was added | Later | OD-26: count disagreements in the first import |
| **Q04** | An old value stays in use without a sign | M2.5 counts outdated values. **One gap:** an activity of which only the detail is stored was not counted | **Repaired** | Shown beside the value itself in M3 |
| **Q05** | Texts of unexpected errors reach the log | Confirmed with an invented marker: in the log, not in the answer. No handler touches personal values, and synchronization logs fixed codes only | Later | Before the first endpoint with personal data |
| **Q06** | Node typings, and lost focus | **Confirmed in Chromium:** after "Check again" the focus was gone | **Repaired**, both | - |
| **Q07** | Milestone papers outgrow the program | Confirmed | **Clarified:** requirements say that they are history and where the current state is. Old reports were not rewritten | - |

The audit's ten proposals for meanings (D-01 to D-10) are listed as [proposals](../database/open-decisions.md#meanings-for-m3-and-later). None
is approved or built. Its three dashboard sketches are ideas for M3, and none of their code is used.

## D. What is guaranteed now

- **Every interpretation of a stored record checks the hash first.** The pages of a window are checked when it is resumed. The rules are in
  [identity and revisions](../database/identity-and-revisions.md#hashing).
- **Damage is never repaired by guessing.** Text and hash stay as they are. The last good value stays in use and counts as out of date.
- **Recovery needs no special step.** When the record is next read, it is saved as a new revision, also with the same content. If it lies outside the
  days that are read again, it waits for a later check or for the owner to ask for it. Details and files are not read each time, so they wait
  until the list changes, until they are due, or until the owner asks for that activity.
- An older revision never takes the place of a damaged one, also when the rules change. Damage in one record does not stop others.
- A damaged record is no evidence that something disappeared, and no day is counted from one. An interrupted window whose saved pages are
  damaged is read from its start again.

While testing, two mistakes in the first version of this repair were found and corrected: a damaged text that is not JSON any more
stopped the check for absent records, and a query looked through all stored results for each observation. The review found more (section G).

Of the 19 new tests, 16 fail without the repairs. The other three guard what has to stay as it is.

## E. Acceptance

| Gate | Result | Evidence |
|---|---|---|
| 1. Repository | PASS | Section B |
| 2. All findings | PASS | Section C |
| 3. Raw integrity | PASS | 12 tests in `test-stored-integrity.R` and 5 in `test-sync-integrity.R` |
| 4. Clock and outdated state | PASS | 2 tests in `test-sync-integrity.R` |
| 5. Nothing accepted before is broken | PASS | On this Mac: all backend tests (17,181 expectations), 38 decoder, 45 component and 25 browser tests, lint, types, build and `npm audit`. No earlier test was removed or changed |
| 6. Privacy | PASS | No message contains content, tested with markers. No request to Garmin |
| 7. Documents and contract | PASS | `make contract`, types generated again |
| 8. Test speed | PASS | Section F |
| 9. Independent review | PASS | Section G. Final verdict: accept |

**Do the tests notice a fault?** 18 faults were planted one at a time in a copy, such as no comparison of hashes or falling back to an older
revision. The first round missed one, a damaged earlier source under new normalization rules. A test was added, and now all 18 are noticed.

## F. Performance

| Measure | Before | After |
|---|---:|---:|
| Backend tests, one process, this Mac | 482 s, 463 tests, 16,855 expectations | 448 s, 482 tests, 17,181 expectations |
| Preparing one test database | 89 ms | 10 ms |
| Reading one payload, with the hash | 0.13 ms | 0.16 ms |
| Interpreting one of 500 activities | 6.1 ms | 6.4 ms |
| Hash of the largest payload, 64 KB | - | 0.06 ms |
| Largest memory of the tests | 431 MB, in two runs one after the other | 589 MB, in one run |

- **Where the time goes:** many small SQL statements in whole synchronizations. One file, `test-sync-review.R`, takes 40% of the total. Creating a
  database by migration was the only large cost that tests do not need. Each test now copies an empty one that was migrated once.
- **In CI** the files run in two processes that share nothing. The second part is "every file that is not in the first", so none can be
  forgotten. On a computer of the owner `make test-backend` still uses one process.
- No test was removed or shortened, no time limit was raised, and no production code was changed for speed.

## G. Independent review

A reviewer that had not written the change worked in its own copy, with its own damage tests. First verdict: **accept after fixes**.

| Finding | Severity | Reproduced | Result |
|---|---|---|---|
| Days were counted from pages of an interrupted window without checking them: a day with 20 activities was called empty, or damaged text made four executions fail | Should fix | Yes | Fixed: such a window is read from its start again |
| The corrected text in Settings said that only synthetic answers were ever read. The owner's check has read real ones | Should fix | Read | Fixed |
| Damaged samples were refused, but never replaced when the same file was read again | Should fix | Yes | Fixed |
| A damaged hash gave a revision the wrong cause and one needless download | Minor | Yes | Fixed |
| Three statements in the documents went too far | Minor | Partly | Corrected |

The same reviewer then tried to break the corrections: a crash right after a restart of a window, new damage in every execution, divided windows,
notes about absent records, and eight kinds of damage to recordings. Final verdict: **accept**. One of the eight, a recording that lost all its
samples, was not replaced yet. That is fixed as well, with a test that failed before.

## H. Size of the change

Backend code: 118 lines added and 42 removed, in 5 files. Tests: 390 added, almost all in two new files. No new dependency, service, migration or setting.

## I. Before M2.6

Not started, and each point needs the owner:

1. **Policies:** deleted data in backups (OD-02), fields removed from history (OD-04), backup encryption and place (OD-05), how often to synchronize
   (OD-33), shortened activities (OD-34), time zone tables (OD-35), protection of history (OD-36), and how long copies made before a migration
   stay.
2. **To build before real data:** encrypted backups with a tested restore, deletion with a ledger, and proof that a restore or a synchronization
   brings nothing deleted back.
3. **To settle with Garmin's terms and the owner:** that this use is allowed, requests per day, the earliest day of the history, and where the
   key is configured.
4. **To check with the first real records, in small steps:** units and types of the dictionary (OD-23 to OD-30, OD-37, OD-38, F03), whether files
   belong to their activities, and how often list and detail disagree. Each step needs conditions for stopping and a way back.
5. **To measure:** queries with years of data (OD-22).
