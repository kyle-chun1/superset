# 1. Approved stack and modular monolith

**Status:** Accepted in M0 by the project owner

**Context.** One user, sensitive data, a home server, and a focus on statistics.

**Decision.** React and TypeScript in front of an R and Plumber backend with one SQLite
file, in one repository.

**Consequences.** Statistics stay in R beside the data, and there is little to operate.
Plumber handles one request at a time, which suits a single user. Long computations will
need a background process in M5.
