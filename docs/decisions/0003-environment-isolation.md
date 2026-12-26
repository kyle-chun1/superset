# 3. Isolate databases by environment

**Status:** Accepted in M1.1

**Context.** A test must never be able to reach real data.

**Decision.** Test databases must be under the system temporary directory, after symlinks
are resolved. Test and production have no default path. Each file records its environment,
and other environments refuse it. The server accepts only loopback addresses.

**Consequences.** Two independent checks have to fail before a test touches real data.
Copying production data into development will need a deliberate tool.
