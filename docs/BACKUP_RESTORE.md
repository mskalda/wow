# Backups and restore

## What is backed up, when, where

| | |
|---|---|
| Databases | `acore_auth`, `acore_characters`, `acore_world`, `acore_playerbots` (empty/missing ones are skipped with a warning) |
| Method | `mysqldump --single-transaction` per database (consistent per database without locking the game), gzip |
| Schedule | daily at `BACKUP_TIME` (default `04:30` UTC) by the `backup` service |
| Target | `BACKUP_PATH` on the host (production: `/srv/wow/backups`), mounted at `/backups` |
| Verification | every backup: SHA-256 checksums, gzip integrity, dump completion marker — a backup directory only appears under its final name after it passed |
| Restore test | weekly (`BACKUP_RESTORE_TEST_WEEKDAY`, default Sunday): the newest backup is restored into scratch databases `wowverify_*`, table counts are compared with the manifest, scratch databases are dropped. Production databases are never touched |
| Retention | newest 14 `daily` (`BACKUP_RETENTION_DAILY`) + newest 10 others (`BACKUP_RETENTION_OTHER`: manual, pre-upgrade, pre-restore). Pruning only ever deletes backup directories created by this tool |
| Monitoring | the `backup` container turns **unhealthy** when the last scheduled backup failed or the newest good one is older than `BACKUP_MAX_AGE_HOURS` (30 h) |
| Automatic extra backups | `pre-upgrade-…` before migrations whenever a new image revision is deployed (`BACKUP_BEFORE_MIGRATION=1`); `pre-restore` before every restore |
| Disk guard | a backup refuses to start when less than `BACKUP_MIN_FREE_MB` (2 GB) plus an estimate of its size is free |

Layout of one backup:

```
/srv/wow/backups/20261204T043000Z_daily/
  acore_auth.sql.gz  acore_characters.sql.gz  acore_world.sql.gz  acore_playerbots.sql.gz
  SHA256SUMS  MANIFEST            # MANIFEST: image revision, table counts, sizes, tool versions
```

Each database is dumped in its own transaction, a few seconds apart. For a backup that is also consistent **across**
databases (e.g. before risky maintenance), stop the world first: `wowctl stop-world 120 && wowctl backup --label
maintenance && wowctl start-world`.

## Commands

```bash
wowctl backups                               # list
wowctl backup                                # manual backup now (label "manual")
wowctl backup --label before-patch
wowctl verify-backup latest                  # checksums + integrity
wowctl verify-backup 20261204T043000Z_daily --restore-test   # full scratch restore test
```

## Restore (explicit administrative action only)

Nothing in this stack ever restores, overwrites or deletes a production database automatically. A restore happens only
when an administrator runs it and confirms by typing the backup name:

```bash
wowctl restore 20261204T043000Z_daily                         # all databases in the backup
wowctl restore 20261204T043000Z_daily --db acore_characters   # only one database
```

What `wowctl restore` does:

1. Dry run: shows which databases would be replaced from which backup.
2. Asks you to type the backup name. Anything else aborts with "nothing changed".
3. Stops the worldserver gracefully (saves players, up to 300 s) and the authserver.
4. Verifies the backup (checksums, gzip integrity, completion markers).
5. Refuses if characters are still flagged online (`--force` only after a crash).
6. Takes a `pre-restore` safety backup of the current state.
7. Drops and recreates each selected database from its dump.
8. Starts authserver and worldserver again.

If anything fails, the servers are deliberately left stopped and the reason is printed. If no `restoring <db>` line
was printed, nothing was changed and `wowctl start-world` brings both servers back. Otherwise restore a complete
backup (e.g. the `pre-restore` one) before starting them.

Restoring single databases is possible but can leave references between databases inconsistent (e.g. characters of
accounts that no longer exist, Playerbots data for other characters). Prefer restoring all databases of one backup
together unless you know exactly why you restore only one.

**Rolling back an upgrade:** set `WOW_IMAGE_TAG` back to the previous tag in Coolify, Deploy, then
`wowctl restore <the pre-upgrade-… backup>`. AzerothCore has no down-migrations, so the older version must not run
against a database that newer migrations already changed.

### Restore without wowctl (inside the backup container)

```bash
docker exec -it <backup-container> wow-restore <backup-name>                       # dry run
docker exec -it <backup-container> wow-restore <backup-name> --confirm-overwrite   # after stopping world/auth yourself
```

## Offsite copies (disaster recovery)

Local backups protect against mistakes and bad upgrades, **not** against losing the VPS or its disk. Copy
`/srv/wow/backups` to another machine regularly, for example with [restic](https://restic.net/) (encrypted,
deduplicated) from a cron job on the VPS or by pulling with `rsync` from your own machine:

```bash
rsync -a --delete-after user@vps:/srv/wow/backups/ ~/wow-backups/      # pull, from your PC/NAS
```

Treat backups as sensitive: they contain account names, e-mail addresses (if set) and SRP6 password verifiers, which
allow offline password guessing. Encrypt offsite copies and keep the directory `0750`, root-owned.

### Recovering on a new host

1. Prepare directories and client data on the new host as in [COOLIFY_DEPLOYMENT.md](COOLIFY_DEPLOYMENT.md), deploy
   with the same `WOW_IMAGE_TAG` that wrote the backup (see its `MANIFEST`). New database passwords are fine.
2. Copy the backup directory into the new `BACKUP_PATH`.
3. `wowctl verify-backup <name> --restore-test`, then `wowctl restore <name>`.
4. Deploy the version you want to run; `db-import` applies any newer migrations.
