# 10. Synchronization

**Status:** The 39 decisions behind this are the owner's ([specification](../milestones/m2.5-specification.md), December 2026).
How they are built is described here. The owner merged it on December 28, 2026.

**Context.** Years of history have to be read through an interface with unknown limits, by a home computer that may sleep,
lose its connection or be switched off at any moment. Nothing may be stored twice, lost without a trace, or asked for
without limit.

**Decision.** One R process with one queue in the same SQLite database. It asks for one thing at a time and saves each answer
together with everything that follows from it, in one transaction. What it does is described in
[synchronization](../integrations/synchronization.md).

## Choices made while building

| Question | Choice | Not taken, and why |
|---|---|---|
| Who may write | **Two locks.** A lock of the operating system on a file beside the database, and a lease with a number in the database that every transaction checks | Only a lease: after a crash, everybody waits for 3 minutes, and a process that slept could still save. Only a file lock: it cannot tell a replaced owner to stop |
| Time | The time since the computer started, with the ordinary clock for showing it. A random text from the system tells one start from another | The ordinary clock alone: setting it back would release used up limits |
| Heartbeat | Renewed between steps by the same process, with a lease longer than any step | A second process: more to fail, and it could keep a stuck worker alive |
| How much is planned | Only the next range of days of each kind | The whole history at once: thousands of rows that are outdated after a change of the settings |
| Coverage | One row for each day and kind of data | Ranges: smaller, but joining and splitting them is a source of errors. 20 years take about 3 MiB |
| Counting requests | One row for each physical attempt, written before it is sent | Counters: smaller, but a crash or a changed clock makes them wrong without a trace |
| Repeating | One place for all kinds of requests. The Garmin client sends each request once | Repeating in the client: attempts would be hidden from the limits |
| Refusals | One refused item fails and the others go on. A whole kind stops only if its newest data is refused too: the latest days, or the three newest activities after nine refusals without an answer | Stop after a number of refusals: a group of old or odd items would then end the reading of everything new. Never stop: without access to files, every activity would be asked for |
| Shares | The kind that is furthest behind its share in the last 24 hours comes next | Fixed numbers for each execution: small budgets would never reach the history |
| A doubtful file | Stored but not used | Not stored: another download would be needed after every correction of the rules |
| Real access | Refused in the code, by one constant | A setting: it could be switched on by accident |

## Consequences

- No other service, package or database is needed.
- A long history takes days. That is intended: 500 requests a day are the owner's ceiling.
- One item needs about 45 ms of the computer, and each request waits at least one second. The waits decide the speed.
- Two copies of one database would each have their own limits.
- Before the first real import, one line of code must change. That is part of M2.6 and needs the owner.
