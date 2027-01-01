# 12. Security hardening before real data

**Status:** Built with synthetic data. Waiting for the owner's review. The code still permits no live stage.

**Context.** A review after M2.6 found seven ways around its protections. Each was reproduced on the merged code first. The
[report](../milestones/m2.6-security-hardening-report.md) has the evidence.

## Decisions

| Finding | Now |
|---|---|
| S1. G1 also did waiting work | G1 has a path of its own: one exchange of the key. It opens no queue, recovers nothing and refuses `--retry` |
| S2. Rows could vanish from the list of deletions | The list, a small file beside the database and the newest ledger on the backup disk must agree before anything is read from Garmin, saved to the disk or restored |
| S3. Any restore test counted for any backup | An authorization holds the hash of one backup, its manifest and ledger, both keys and both disks. Both identities must have opened that backup. All of it is worked out again at each execution |
| S4. Keys and place for backups could be exchanged | The pair of keys is noted in the database and on the disk, and only `rotate-keys` changes it. A restoration takes the keys of the database, or shows them if it is lost. Files and folders must be the owner's alone, with a direct path. The volume and the folder are checked again before and after a backup gets its name |
| S5. A prepared restoration looked at counts only | It looks at every value of the tables that protect the owner, and again after the old files were moved. From then until the new file is in place nobody else can write into the old one. The new file is compared with the confirmed one under its final name |
| S6. Every local program could read the status, and the log had request paths | A random key for each start, a cookie for the browser, and fixed names in the log |
| S7. FileVault stood for every disk | Each volume is asked for itself. No answer means not ready |

## The list of deletions

`<database>.directives` holds the number of the newest ledger, a hash of every row of the list, and the hash of the ledger file. A
change is announced in it before it is committed, and confirmed after. So an interruption leaves the old state or the announced one, and
both are recognized. Anything else stops with a fixed code. `verify-ledger` makes a lost or damaged file again, if the newest ledger, opened
by the owner, says the same as the database, and after the owner has compared the receipt that it shows. It never replaces a file that can be
read and says something else.

If the database is lost, the **receipt** replaces it: the number and the first 16 digits of the hash of the newest ledger. A number alone
would also fit a ledger that somebody else encrypted with the public keys.

**What this trusts.** The file is not signed. It notices a change with SQL, a database from earlier, an old or exchanged ledger, and a
half-finished change. It does not notice somebody who replaces the database, the file, and the ledgers on the disk together. Only a
receipt that the owner keeps elsewhere does.

## The local API

The health of the application is open. Everything else, also addresses that do not exist, needs the key or the cookie. The backend makes
both at each start and forgets them when it ends. The key is in a page beside the database that only the owner's account can read.
`make open` opens it, and it sends the key in the body of a form, through the same local address as the application.

| Keeps out | Does not keep out |
|---|---|
| Other accounts of the computer | Any program that runs as the owner. It can read the page, and the database itself |
| Programs that can only reach the network, such as isolated ones | Somebody who takes the port of the frontend while it is not running, and gets the key from a page that is opened then |
| Web pages, together with the checks of host and origin | Another local server that the owner's browser visits under the same address: browsers send cookies to every port |

## Not taken

| Option | Why |
|---|---|
| A key in the macOS Keychain or the Secure Enclave that signs the file | It would notice more only if other programs of the owner could not use it. Needs a signed program of its own, so it is the owner's decision |
| A second account for the backend | The only real boundary against programs of the owner. It changes the computer, so it is the owner's decision. Planned for the server |
| Accounts and passwords | One person uses this |
| A switch for disks that the system does not describe | It would be used once and forgotten |

## Limits

- The first `set-up-backups` approves the keys in the settings, and shows them. Nothing older could say whether they are the right ones. The same
  holds for a database and a disk from before migration 0007.
- A backup disk needs a file system with owners. That it is the same for the disk with the database is not checked.
- Access control lists and a program with administrator rights are not looked at.
- The system says that a volume is encrypted. Nobody can check how good its password is.
- On Linux, encryption below a RAID or over several disks counts as unknown.
- Times are not part of the evidence for a stage. Its backup must be new when it is authorized, and a later ledger ends its use.
