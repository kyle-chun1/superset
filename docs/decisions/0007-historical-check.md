# 7. Historical dates in the live check

**Status:** Accepted by the owner, December 26, 2026

**Context.** The first live check covered the latest week, which had no records. The owner needs
to check a week that has some, without turning the tool into an importer. Real records will be
seen for the first time, so the report must be safe with content nobody has seen.

**Decision.**

- **Range.** At most 7 days, both ends included, never in the future. There is no override.
- **Order.** Arguments are checked before settings, the key and the network. Messages never
  repeat an argument.
- **Field names.** A name is printed only if Garmin documents it. The earlier rule accepted
  anything shaped like an identifier, which could be a person's name or a token. The list of 691
  names comes from the six schemas in use.
- **Report.** Always six entries, so a missing one is never ambiguous. Added `skipped`, `reason`,
  `valid_records`, `invalid_records` and `missing`. Existing fields keep their names.
- **Exit status.** 2 now also covers an incomplete list. Before, that was 0.
- **Permission refused** still affects one kind of data only, as in M1.2.

**Consequences.** The name of an undocumented field stays hidden, so investigating one needs the
owner. The list of names must be renewed if Garmin publishes a new document.

**Limits accepted provisionally.** More than five activities in a range can give an incomplete
list. The activity opened for detail may not be the intended one. A whole run has no deadline. Only
the first element of a nested list is described.
