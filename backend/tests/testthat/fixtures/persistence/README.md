# Serialization vectors

Invented values. `expected` and `sha256` were written by a separate Python script that follows
[the specification](../../../../../docs/database/identity-and-revisions.md#deterministic-serialization) with Python's own JSON
reader, number formatting and `hashlib`. They were not produced by the R code they test. Any platform must
give the same bytes.
