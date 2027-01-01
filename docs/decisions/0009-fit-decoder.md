# 9. FIT decoder

**Status:** Accepted by the owner, December 27, 2026, after the decoder read all three files of the
[owner's check](../milestones/m2.4b-report.md).

**Context.** Original files should be FIT files inside a ZIP archive. They are untrusted input, contain location and
identity, and must be decoded without exhausting the owner's computer. The owner prefers R where it fits, and does not
want a FIT decoder written from scratch.

**Decision.** Use the JavaScript package **`fit-file-parser` 7.2.0** in a separate, restricted Node.js process. It checks
the structure and checksums and hands over each field as stored. A small module applies invalid values, scale and offset
from a fixed table of known fields.

## Candidates

All were read at the source, and three were run on the same synthetic files and on public sample files.

| | `fit-file-parser` | fitdecode | FITfileR | Garmin FIT SDK |
|---|---|---|---|---|
| Version | 7.2.0, December 2026 | 0.11.0, August 2025 | 0.1.16, January 2025 | 21.223.0 |
| Maintainer | One person, very active | One person | One person, quiet | Garmin |
| Source | [GitHub](https://github.com/jimmykane/fit-parser), npm | [GitHub](https://github.com/polyvertex/fitdecode), PyPI | [GitHub](https://github.com/grimbough/FITfileR) only, not on CRAN | npm and others |
| Language | JavaScript, already required here | Python, not used here | R | Several, including JavaScript |
| License | MIT, free to redistribute | MIT, free to redistribute | Artistic 2.0 | **Garmin's own agreement** |
| Dependencies | `buffer`, `base64-js` (MIT), `ieee754` (BSD) | None | Seven R packages that are not installed here | None |
| Platforms | Any with Node.js | Any with Python | Any with R | Any with Node.js |
| Profile | Own table. Not used here | 21.171 | March 2022 | Current |
| Invalid values | Raw value given, handled by our table | Correct | **Reported as data: 255 bpm, 65,535 W, 12,607 m** | Not run |
| Damaged checksum | Refused | Refused | **Accepted, with a changed distance** | Not run |
| Cut-off file | Refused | Refused | Stops with an error | Not run |
| Compressed times | Correct | Correct | **Failed on the test file** | Not run |
| Files that follow each other | Correct, split first | Correct | **Reads only the first** | Not run |
| Unknown and developer fields | Kept apart, by number | Kept apart. Refuses a developer field without its source | Unknown fields dropped | Not run |
| Laps, sessions | Yes | Yes | Yes | Yes |
| Limit on memory | Enforced by Node.js on both systems | **None that works on macOS** | R has one | As the first |
| Integration | One small process | A third language to install and maintain | Direct, but slow and unsafe here | One small process |

Also considered: python-fitparse is the older relative of fitdecode. The Rust and Go decoders need a toolchain
that is not installed, and offer nothing decisive here.

**Garmin's SDK was read and not run.** Using it means accepting an agreement that limits distribution and calls the SDK
confidential. Only the owner can accept that, and this repository is public.

**FITfileR would have been the choice in R.** It turns "no measurement" into plausible-looking numbers, so it cannot be used.

**The shorter `fit-file-parser/raw` entry point was tried and rejected.** With compressed times it demands a time field in
the definition. The protocol does not, and two of the public sample files do not have one.

## Restrictions on the process

| Danger | Protection |
|---|---|
| Too much memory | Node.js ends itself at 256 MiB of heap. What lies outside is bounded by the accepted sizes. The R process also measures the total and ends the decoder above 512 MiB |
| Never finishing | Ended at its time limit, or if the R process disappears |
| Reading or changing other files, starting programs | Node.js permission mode: it may read its own code, one file, and for storage the list of approved fields |
| Network | Permission mode in Node.js 24 does not cover it. `guard.mjs` refuses every built-in module except four and removes the global functions |
| Leaking through errors | Error output is discarded. Every failure becomes a fixed code |
| Leaking through a crash | Core dumps are off |
| Settings and credentials | The process gets an empty environment |

**Measured on macOS, arm64:** 55 MiB for a tiny file, 169 MiB for 24,000 samples. Files built to use up memory were
stopped at 320 to 374 MiB. On macOS the usual limits of the operating system (`RLIMIT_AS`, `RLIMIT_DATA`, `RLIMIT_RSS`) had no
effect in a trial, so the design does not rely on them.

The network protection guards against mistakes and a compromised file. It is not a sandbox of the operating system. Since M2.6 there is one: [decision 11](0011-real-data-readiness.md).

## Dependencies

| Package | Why | Notes |
|---|---|---|
| `fit-file-parser` 7.2.0 and three small ones, 1.9 MB | No installed package reads FIT | Exact version and checksums in `package-lock.json`. Installed without running scripts. Published with provenance. Checked by `make audit` and CI |
| `processx`, `ps` | Start, limit and measure the process | Already in `renv.lock`. Now listed as direct |
| Node.js for the backend | Runs the decoder | Already required for development. **Production will need it too** |

The archive is read by 170 lines of our own code. R's `unzip()` and the `unzip` program extract to disk under names from the
archive and cannot stop at a true size. A second package would have needed the same checks around it.

The R packages are still not checked for known vulnerabilities, as before.

**Consequences.** A new version of the parser or the field table needs the same tests again. The table comes from fitdecode
and agrees with two independent tables on every scale and offset they share. A field newer than 21.171 is counted as unknown.
The owner's files use profile 21.186. Every field in our table is the same in 21.171, 21.188, 21.195 and 21.223. The
table of 21.186 itself was not available.
