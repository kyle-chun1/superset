# Synchronization

**Status: built, and tested with synthetic data only.** Reading from Garmin is **switched off in the code** until the owner
permits a [stage](#stages-of-the-first-live-use). No schedule exists. Why it is built this way is in
[decision 10](../decisions/0010-synchronization.md).

## What one execution does

One process, one item at a time, one request at a time.

1. **Take ownership** of the database, or stop if somebody else has it.
2. **Clean up** after an execution that ended without a trace.
3. **Plan** the recent days, a part of the history, and a part of what was read long ago.
4. **Work** through the queue. Each answer is saved together with everything that follows from it.
5. **Stop** when nothing is left, or at a limit. The next execution goes on at the same place.

| Kind of work | What it does | Requests |
|---|---|---|
| `window` | Reads a range of days of one kind of data | 1, or 1 for each page of activities |
| `detail` | Reads one activity | 1 |
| `recording` | Reads and decodes one original file | 1 |
| `interpret` | Turns stored answers into observations | 0 |

Data is saved by the [functions that existed before](../database/operations-and-recovery.md). There is no second way in.

## Using it

From `backend/`, after `make db-init`:

| Command | Effect |
|---|---|
| `Rscript garmin_sync.R --status` | Prints what has been read, what waits and what needs attention |
| `Rscript garmin_sync.R --revalidate` | Interprets what is stored again. Contacts nobody. Always begins at the start, and skips quickly what has not changed |
| `Rscript garmin_sync.R --cancel` | Asks a running synchronization to stop. What it has saved stays |
| `Rscript garmin_sync.R --stage G1` | One execution of an authorized [stage](#stages-of-the-first-live-use). **No stage is permitted today** |
| `Rscript garmin_sync.R --live …` | **Refused** until the owner permits ordinary use |

`--live` will take `--incremental`, `--backfill` or `--reconcile` for one part of the work, `--only` for some kinds of data,
`--activities FILE` for single activities from a private list, and `--retry` for what has failed. `--if-due` does nothing if the last execution for everything began less than six hours ago, complete or not, so four a day are routine, and
missed ones become one. **None of them changes a
limit, a wait or a check.** A scheduler would later use the same command.

Exit status: 0 done, 2 stopped at a limit or by the owner, 1 refused, failed, or something important could not be read:

| Reason of a finished execution | Meaning |
|---|---|
| `recent_days_unread` | Some of the latest days of a kind of data could not be read, for example because they wait after a failure |
| `provider_refused` | Garmin does not allow a kind of data |
| `decoder_missing` | Files wait, because the decoder is not installed here, or cannot be [isolated](garmin-files.md) |
| `stage_days_unread` | A stage has ended although some of its days or records could not be read |

Before it begins, an execution can be refused with `backup_disk_missing`, or with a code for the
[list of deletions](../backup-and-recovery.md#the-deletion-ledger). Nothing is asked from Garmin while it is uncertain what was deleted.

**The last success** is the end of the last execution that read the latest days of every kind of data and had no failure and no
such reason. One for a part, such as `--backfill` or `--only sleep`, can end with status 0 and still does not move it.

## Limits

These are Superset's own ceilings, lowered by the owner for the first live use (from 100, 150 and 500). Raising them needs evidence and the owner. **Garmin documents none**, and nothing here is a statement about what Garmin allows.

| Attempts | One execution | Any 60 minutes | Any 24 hours |
|---|---:|---:|---:|
| All together | 50 | 75 | 250 |
| Original files, included above | 10 | 15 | 50 |
| Access tokens, included above | 2 | 4 | 8 |

**Every physical attempt is counted before it is sent**, also repeated ones and those without an answer. If the process dies
in between, the attempt stays counted.

| | JSON | Original file | Access token |
|---|---|---|---|
| Wait between two attempts | 1 s | 3 s | 10 s |
| Attempts for one read | 3 | 2 | 1 |
| Deadline | 30 s | 120 s, then 60 s for decoding | 30 s |

- Between two attempts of different kinds, the longer wait applies.
- Waits before another try: 2 s, then twice as long each time, up to 60 s, plus up to half of that at random. Never above 60 s.
- A time that Garmin asks for with `Retry-After` is respected, up to 30 days. Without a usable one, a rate limit means
  15 minutes without any request. This holds for every kind of request and across executions.
- An execution takes at most 10 minutes, and 30 with `--backfill`. In the last 30 seconds nothing new begins.
- A refused key stops everything until the owner uses `--retry`.

**8 tokens in 24 hours mean at most 8 executions with requests a day**, because a token is never stored.

### If the clock is wrong

Limits use the time since the computer started, so setting the clock back or forward releases nothing. A random text that the
system makes at every start says whether the computer was started again. **One case cannot be noticed:** the clock is changed
while the computer is off. Then an attempt that seems to lie in the future counts as made now.

If the clock is ahead by a day, a new access token looks as if it had expired. Then everything stops as with a refused key.
After the clock is right, `--retry` goes on.

What was read while the clock was ahead keeps that time. Later answers still replace it, because one execution reads one thing after the
other and the order of reading decides, not the clock. The later checks of those days wait as much longer as the clock was ahead.

## Stages of the first live use

The owner permits live use step by step. **None is permitted today.**

| Stage | Reads | Most requests | Files | Tokens | Executions | Valid for |
|---|---|---:|---:|---:|---:|---:|
| G1 | Nothing. Only asks for an access token | 1 | 0 | 1 | 1 | 24 h |
| G2 | One day | 50 | 10 | 2 | 2 | 48 h |
| G3 | 7 days | 150 | 30 | 4 | 4 | 72 h |
| G4 | 30 days | 500 | 100 | 8 | 8 | 7 days |
| G5 | 90 days | 1,500 | 300 | 24 | 24 | 14 days |
| G6 | The history that the owner names | 7,500 | 1,500 | 120 | 120 | 30 days |

These are the highest values that can be authorized. The limits above hold as well.

**Two things must agree.** The code must name the stage in `LIVE_STAGES_PERMITTED`, which is a reviewed change. And the owner authorizes it
with a private file and a confirmation:

```json
{"stage": "G2", "first_day": "2030-05-10", "last_day": "2030-05-10",
 "domains": ["activities", "daily", "sleep", "hrv", "body"],
 "max_requests": 50, "max_files": 10, "max_tokens": 2, "max_executions": 2,
 "valid_hours": 48, "garmin_terms_confirmed": true}
```

`superset_admin.R authorize-stage --request FILE` shows what is still missing, such as a fresh backup, a restore test of **this backup** with
both identities, a complete check, encryption of both volumes, or the acceptance of the stage before. The authorization holds exactly this
backup, its ledger, both keys and both disks. If one of them differs later, the stage is refused with `stage_recovery_differs`, and needs a
new authorization. So the backup disk stays connected during a stage.

G1 does nothing but exchange the key once. It takes up no waiting work and has no `--retry`. G1 takes the same file without days and domains. An authorization fits one
database, one version of the code and one file of settings. It ends when it is used up, expires or is withdrawn with `end-stage`, and after a restoration.

**Every request is compared with it**, whatever the plan says: kind, days, numbers and time. A stage stops at once, and for good, for example if a
key or access is refused, Garmin asks to wait, unapproved fields would be stored, or something unexpected happens. Afterwards
`stage-report` shows numbers and fixed codes only, and `accept-stage` opens the way to ask for the next one. That needs everything to be read, or refused by Garmin for good: then the stage ends with
`provider_refused`, and the report says for each kind how many days are missing. Nothing advances by itself.

A stage reads its days and what follows from them, such as a second look at a recording that contradicts its activity. It takes up
nothing older again.

After unapproved fields or more requests than authorized, all writing stops until `superset_admin.R check` is complete. Files are only
downloaded where they can be decoded in isolation.

After a [restoration](../backup-and-recovery.md#restoring) no authorization is valid, and counted requests and pauses stay.

## Which days

| Data | Read again each time | Checked again after | Longest range |
|---|---:|---:|---:|
| Activities | 14 days | 30 days | 90 days |
| Daily health | 7 | 30 | 365 |
| Sleep | 7 | 30 | 31 |
| HRV | 7 | 30 | 28 |
| Weight | 14 | 30 | 364 |
| Details of an activity | If the list has changed | 90 | - |
| Original file | If time, distance or laps have changed | 180 | - |

- **History** goes back to `history_start`, from new to old. Empty ranges do not end the search. Without this setting only gaps
  after the first day that was read are filled.
- **Shares** of the requests: 70 % recent, 20 % history, 10 % checks. After the history is complete, 70 % and 30 %. A share that
  is not needed goes to the others. The shares are counted over 24 hours, so they also hold with small budgets.
- Work that an earlier execution left over comes first in its share. So nothing waits forever.
- The numbers for checks are targets. What is overdue is shown.

### Complete, empty, partial, failed

For each day and kind of data the database knows how the last read ended. **A day without a row was never asked for.**

| State | Meaning |
|---|---|
| Complete | The range was read to its end, and for activities an empty page has proved the end |
| Empty | Complete, Garmin sent nothing for this day, and everything else in the answer has its place |
| Complete, number unknown | Read to its end, but the answer had something without a usable date, or something that the owner has deleted here. It could belong to this day |
| Partial | Some pages were saved |
| Failed | The last attempt failed. If the day was complete before, it stays complete |

A range with more than 200 activities is divided in halves. **A single day that is still too much stays incomplete** and is shown.

These are different things and are never mixed: the day was read, the answer is stored, it was interpreted, a recording is
in use.

### Records that disappear

If a complete check does not have a record that is stored, this is noted. **Nothing is ever deleted because of it.** After three
checks, each at least 30 days apart, the record is shown to the owner as not found. If it comes back, the count ends and its
history stays.

**Not found does not prove that it was deleted.** One check can miss an activity if another one is deleted while pages are read.
And an activity that was moved to a day before `history_start` is outside of every check.

## Does a file belong to its activity?

Garmin's identifier says so. **The file must also not contradict the activity** in when it started, how long it took and which
sport it was.

| | Agrees | Needs a look | Contradicts |
|---|---|---|---|
| Start | Up to 5 s | Up to 60 s | More |
| Elapsed time | Up to 5 s or 1 % | Up to 30 s or 5 % | More |
| Sport | Listed as the same or a broader kind | - | Listed as another |

| Result | When | Used? |
|---|---|---|
| `verified` | Start, elapsed time and sport agree | Yes |
| `partially_verified` | Start or elapsed time agrees, and nothing contradicts | Yes |
| `review_required` | Something needs a look, or no time can be compared | No |
| `conflict` | Something contradicts | No, quarantined |
| `unsupported` | Several sports in one file | No |

- The limits and the list of sports are in [one definition file with a version](../../backend/definitions/recording-identity/1/garmin.json).
- **Most real files will be `partially_verified`**, because the sport of a session is not an approved field and is not stored.
- A file that is not used stays stored. If an earlier one is in use, that one stays in use and is marked as outdated.
- To settle a conflict, the detail is read once more, then the file once more. After that it waits for something new.
- If the owner shortens an activity in Garmin Connect, its file no longer agrees and is quarantined. **Nothing overrides this
  yet.** That is a decision for M2.6.
- Only results and differences are stored as evidence, and no time, place or name.

## When something fails

| Problem | What happens |
|---|---|
| Lost connection, timeout, 429, 502, 503, 504 | Tried again in this execution. Then 15 minutes later, and each time four times as long, up to a day. After 5 tries it has failed, also if a part of its pages was saved. The count goes on when a new day begins, and then only that new day is asked for, once |
| 400, 403 | Failed at once. This item is not asked for again, unless the activity changes at Garmin or the owner uses `--retry`. The latest days are a new item each day. The others of the same kind go on. After three in a row, this kind is left alone until the next execution |
| A whole kind of data is refused | It is not asked for again until the owner uses `--retry`, and it is shown. See below |
| 404 | Failed at once. For a detail or a file, asked again after its interval |
| Garmin access is off or not set up | The execution fails. No item is to blame, and everything stays in its place |
| An answer that cannot be read | Waits for the owner |
| Three failures in a row | The execution ends |
| The database or a definition is broken | The execution ends |
| Interpretation fails, or the newest answer cannot be used | The last good one stays in use and counts as out of date. The answer is stored, so repairing it needs no request |
| A stored answer is [damaged](../database/identity-and-revisions.md#hashing) | The same, until the record is read again. Then the new copy is used. The list is read again within the days above. A detail or a file only when the list changes, when it is due, or with `--activities` |
| Decoder not installed | Files wait. Everything else goes on |

**When does a whole kind count as refused?** Old data that is refused, however much it is, says nothing about the rest. So the
newest data has to be refused as well:

| Kind | Counts as refused after |
|---|---|
| Data by day | 403 for the latest days. Or 400 for them and for other ranges, nine in all, if no day was ever read |
| Details, files | 400 or 403 for nine activities without any answer since, and for the three newest activities that there was an answer for |

**A day that is too large** is found by dividing the range, in each execution again, because the other latest days are read each
time. One such day costs 9 requests for activities and 7 for sleep, instead of one, and 27 and 13 if every day is too large. The usual
limits hold, and the days count as unread. It ends when the day is no longer among
the latest.

**A killed process** leaves ownership for up to 180 seconds, because its last request may still arrive. Then the next execution
takes over, puts back what was open, and removes leftover files from its own private folders only.

An owner that was replaced, or that slept too long, can neither request nor save data: every transaction checks this first. The one
exception is how its last request ended, with a pause that Garmin has asked for. That only makes the next owner wait.

## Settings

Optional: the path of a JSON file in `SUPERSET_SYNC_SETTINGS_FILE`, outside the repository.

```json
{"history_start": "2020-01-01", "run_requests": 50}
```

`history_start` is the earliest day that is ever asked for. It is never guessed, and without it no history is read. Making it later deletes nothing.
`excluded_domains`, for example `["body"]`, leaves kinds of data out: `activities`, `daily`, `sleep`, `hrv`, `body`. Only the owner does that.
A refusal by Garmin is shown as `refused` and excludes nothing.

All names, defaults and allowed ranges are in [settings.R](../../backend/R/sync/settings.R). **No setting can raise a limit on
requests, attempts or time.** How many days are read again can be chosen, up to what fits into one request: 28 for HRV, 31 for sleep, 90 for the others. An
unknown name, a wrong value, or times that leave no room for one file stop everything with a message that does not repeat the value.

## What is kept about it

Requests, executions and finished items for 30 days, and the last success until there is a newer one. Coverage, open items,
checks of recordings and noted absences for good.
There are no addresses, headers, bodies, tokens or messages in any of it. See
[privacy](../database/privacy-and-retention.md).

The state is also in **Settings** and at `GET /api/v1/sync/status`. Both only read the database.

## Limitations

- Nothing here was tested with Garmin's real answers.
- Garmin's list of activities has pages but no snapshot. If an activity is added or deleted while pages are read, one can be
  missed. The next lookback or check finds it.
- An activity without an original file at Garmin is asked for again after 180 days.
- A file is read after the details of its activity. If Garmin does not allow details at all, new files wait too.
- If Garmin takes away the access to details or files while old ones are still being loaded, this is noticed when three new
  activities are refused. Until then, old ones are asked for once each, three in each execution.
- Details or files can stop although Garmin allows some of them. This needs nine refusals without an answer since, and refusals
  for the three newest activities that there was an answer for. It can also happen after `--retry`, which asks for refused ones
  again, and if `--backfill` runs first. Newer activities then wait. It is shown, and `--retry` repairs it as soon as there is a
  newer activity that Garmin allows. Refused activities that were deleted here count until `--retry`.
- Fewer than nine refused activities do not stop the kind. The execution that asked for them is no success, but the next one can
  be. The refused ones are still shown as failed.
- If Garmin never allows a kind of data, no execution of everything counts as a success until the owner leaves it out with `excluded_domains`.
- A range of history that is interrupted five times has failed, also if it got further each time. It is shown and waits for
  `--retry`.
- On a computer where two copies of the database file exist, each copy has its own ownership and limits. **Use one.**
