# Original activity files

**Status: built, and used twice by the owner**, on [three activities](../milestones/m2.4b-report.md) and then on
[one](../milestones/m2.4-report.md#the-last-check). **Both runs are used up. Another one needs a new decision by the owner.** The check stores nothing. Why it is built this way is
in [decision 9](../decisions/0009-fit-decoder.md). Storage is separate and [described here](../database/fit-recordings.md).
[Synchronization](synchronization.md) connects the two with its own limits, and does not contact Garmin before M2.6. This page describes the check.

## What Garmin documents

From the OpenAPI document 1.0.0, read on 2026-12-26.

| Topic | Finding |
|---|---|
| Request | `GET https://personal.connectapi.garmin.com/download-service/files/activity/{activityId}` |
| Identifier | A 64-bit integer in the path. superset keeps it as text, because R rounds whole numbers above 2^53 |
| Answer | 200 with `application/x-zip-compressed`. No other status is listed |
| Token | As for every data request |
| Size, contents of the archive, file format, limits | **Not stated** |

## How a file is handled

1. **Identifier.** Digits only. The host and route are fixed, and no address is ever taken from input or from Garmin.
2. **Download.** Straight to a private file. No redirect. The announced size is checked first and the received size
   always. A transfer in a compressed encoding is refused, because it could hide its real size.
3. **Private folder.** In the system's temporary area, mode 700, file 600, never in the repository or a backup.
4. **Archive.** Checked completely before anything is unpacked, and unpacked only in memory. Names inside it are never
   used as paths.
5. **Format.** Recognized from the content, not the name. Only FIT is decoded. GPX, TCX and others are only named.
6. **Decoding.** In a separate process that can read this one file and its own code. It cannot write, start programs or
   use the network, and it receives no settings.
7. **Deletion.** Right after reading, also after a failure or Ctrl-C. If the computer or the process is killed, the next
   run removes the leftover.

Deleting removes the file from the file system. It is not a promise about what an SSD or a system snapshot still holds.

### Limits

| Resource | Approved | In use |
|---|---:|---:|
| Activities in one run | 1 | 1, enforced by the command |
| Downloaded, each | 50 MiB | 50 MiB |
| Unpacked, each | 200 MiB | 200 MiB, and **32 MiB for one file inside** |
| Files in the archive | 32 | 32 |
| Downloads at a time | 1 | 1 |
| Memory of the decoder | 512 MiB | 512 MiB, of which 256 MiB for its data |
| Whole run | 10 minutes | 10 minutes, with the last 15 seconds kept for cleaning up. One decoding gets 2 minutes |
| Original files kept | 0 | 0 |
| Real observations stored | 0 | 0 |

A file above a limit is refused and reported. No limit is ever raised automatically.

### Requests

| | JSON requests | Original files |
|---|---|---|
| Attempts | Up to 3 | **1** |
| Repeated after a refused token | Once | **Never** |
| Token requests | As needed | **1 in a run** |
| Total | - | **1 download** |

The check asks for no list of activities. It stops at the first credential, permission or rate-limit problem.

## Running the check

**Only the owner uses `--live`.** From `backend/`:

1. Install the decoder, once after updating:

   ```bash
   make -C .. setup
   ```

2. Test this computer. This contacts nobody:

   ```bash
   Rscript garmin_fit_check.R
   ```

3. Make a private list outside the repository:

   ```bash
   install -m 600 /dev/null ~/superset-activities.txt
   ```

   Open it in an editor and write one identifier. It is the number at the end of the activity's address on Garmin
   Connect. An editor keeps it out of the command history. Best is a run from the first check with several laps and at
   least one pause.

4. Check the list. This also contacts nobody:

   ```bash
   Rscript garmin_fit_check.R --activities ~/superset-activities.txt
   ```

5. Run it once. **Switched off since M2.6**: this version refuses `--live`, because the download would be outside of the
   [stages](synchronization.md#stages-of-the-first-live-use).

   ```bash
   Rscript garmin_fit_check.R --live --activities ~/superset-activities.txt
   ```

6. Delete the list:

   ```bash
   rm ~/superset-activities.txt
   ```

Return only the printed report. Never send the list, a file, or the key. Do not repeat step 5 without agreeing on it,
because it downloads again.

### What the report says

The activity is called "Activity 1".

- **Printed:** outcome, HTTP status, sizes, formats, versions, time and memory used, counts of known message types,
  and for each known field its unit, type and how many samples have a value, are marked invalid or lack it. Also counts of
  repeated times, gaps, pauses, laps and sessions, and whether location, device, personal, workout or text data is present.
- **Never printed:** a measurement, a time or date, a place, a name, an identifier, a file name, a hash, the name of an
  unknown or developer field, or a message from Garmin or a library.

For laps and sessions, `samples` counts each sample once: `in_one`, `shared_by_rounding`, `ambiguous`, `beside_an_edge`,
`outside` or `without_time`. These are the [cases](../database/fit-recordings.md#which-lap-a-sample-is-in) `exact`, `rounding`, `ambiguous`,
`adjacent`, `outside` and `no_time`. `within_1_second_of_an_edge` is counted beside them. `summaries_first` tells whether they come before the samples in the file, and `message_time_agrees_with` what
the times of their messages match.

`needs_attention` is true if an activity was not read or a temporary file remained. Outcomes other than `ok`:

| Outcome | Meaning |
|---|---|
| `not_found`, `timeout`, `rate_limited`, and others with an `explanation` | The download failed |
| `skipped` | Not tried, because an earlier problem stopped the run or the time was used up |
| `no_recording` | Downloaded, but no FIT file inside. `contents` lists the formats found |
| `damaged_recording` | At least one FIT file is damaged. The report has a code in its place |
| `too_many_entries`, `entry_too_large`, `unpacked_too_large`, `memory_limit`, `output_limit` | A limit was reached |
| `unsafe_path`, `link_or_special_file`, `duplicate_entry`, `archive_encrypted`, `nested_archive`, `archive_unsupported`, `archive_malformed`, `size_mismatch` | The archive was refused |
| `decoder_failed` | The decoder stopped unexpectedly |

## What is read from a FIT file

`backend/decoder/profile.json` names the known fields of samples, laps, sessions and events with their type, scale, offset
and unit. Its version is 21.171.

- Samples and laps stay in file order. Repeated, backward and missing times are counted and never repaired.
- A value that FIT marks as invalid becomes missing. A true zero stays zero. A field that is not in the file is reported
  apart from one that is there without a value.
- Scale and offset are applied once.
- Laps come only from lap messages. Nothing is calculated from distance.
- A lap or session ends at its **start plus elapsed time**, [as Garmin states](../database/fit-recordings.md#where-a-lap-ends).
  The time of its message is only when it was written.
- Units are **documented** by the FIT profile. Synthetic files show that the arithmetic is right. They cannot show that a
  device follows the profile.
