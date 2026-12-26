# Deployment

**Deferred to M7. Nothing here has been deployed, configured or tested.** The development
server is not suitable for production.

## Intended design

```
Mac / iPad / phone ─> private Tailscale network ─> HTTPS and login ─> Caddy
                                                                       │
                                     React files + Plumber API <───────┘
                                                   │
                                           protected SQLite file
```

The target is the owner's Ubuntu server: native systemd services, non-root service accounts,
no public exposure, no port forwarding, no Docker and no GPU.

| Path | Contents |
|---|---|
| `/opt/superset/` | `releases/`, `current/`, `deployment/` |
| `/var/lib/superset/` | `database/`, `raw/`, `uploads/`, `exports/` |
| `/etc/superset/` | Configuration |
| `/var/backups/superset/` | Encrypted backups |

## Already in place

With `SUPERSET_ENV=production`, the backend requires an explicit database path and does not
migrate at startup. Migrating is a separate step, `Rscript plumber.R --init-db`, to be run
after a backup.

## Needed before production

Authentication, HTTPS, Host header validation, a content security policy, request limits,
service hardening, log retention, backups with a tested restore, and a security review.

## Planned background jobs

| Job | Frequency |
|---|---|
| Garmin and Google Calendar synchronization | Every 60 minutes, and on demand |
| Analytical recomputation | After relevant data changes |
| Database backup | Daily |
| Integrity check | Weekly |
| Restore test | Monthly |

Synchronization must be incremental, transactional, idempotent and free of duplicates, with
retry limits, no overlapping runs, and visible status when a service or credential fails.
Provider limits decide the real intervals.
