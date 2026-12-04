# Troubleshooting

First look:

```bash
wowctl status                          # state, health, restarts, OOM kills, CPU/memory vs. limits
wowctl logs <service> --tail 200       # database, db-init, db-import, realm-config, data-check,
                                       # authserver, worldserver, backup
docker ps -a --filter label=com.docker.compose.service=db-import --format '{{.Names}} {{.Status}}'
```

## Deployment

| Symptom | Cause / fix |
|---|---|
| `required variable WOW_IMAGE_TAG / DB_ROOT_PASSWORD / DB_APP_PASSWORD is missing a value` | set it in Coolify (or `deploy/.env`) |
| `pull access denied` / `unauthorized` for `ghcr.io/mskalda/wow-*` | packages are private: `sudo docker login ghcr.io` on the VPS with a `read:packages` token, or make the packages public ([COOLIFY_DEPLOYMENT.md](COOLIFY_DEPLOYMENT.md#2-make-the-images-pullable)); also check the tag exists (green CI run) |
| `Bind for 127.0.0.1:3724 failed: port is already allocated` | another app uses the port: change `AUTH_PUBLIC_PORT` / `WORLD_PUBLIC_PORT` (the realm list follows `WORLD_PUBLIC_PORT` automatically) |
| `cannot assign requested address` on the port binding | `*_BIND_ADDRESS` is an IP that does not exist on the host (yet) — e.g. the VPN is not up |
| `db-init` fails: `Access denied for user 'root'` | `DB_ROOT_PASSWORD` was changed after the first deployment; MySQL keeps the original one in the `db-data` volume. Set the original value back |
| `db-init` fails about `DB_APP_PASSWORD` | must be ≥ 16 characters and must not contain `;` |
| `db-import` exits ≠ 0 | read its log; typical causes: disk full, interrupted first import. Deploy again — dbimport tracks applied updates and continues |
| Deployment "hangs" for many minutes | first `db-import` fills the world database (5–20 min); `docker compose up` waits for it |
| `data-check` fails: `client data incomplete` / counts too low | extract the data ([CLIENT_SETUP.md](CLIENT_SETUP.md)), check `CLIENT_DATA_PATH` is the absolute path of the directory that **contains** `dbc/ maps/ vmaps/ mmaps/` |
| `data-check` fails: `not readable by uid 1000` | `sudo chmod -R a+rX /srv/wow/client-data` |
| Resource shown as *degraded/exited* in Coolify | the four one-shot services exited 0 on purpose; check the long-running ones with `wowctl status` |

## Worldserver

| Symptom | Cause / fix |
|---|---|
| `starting`/unhealthy for a long time after the first deployment | map loading + mod-playerbots creating bot accounts/characters; the health check allows 20 min. Follow `wowctl logs worldserver -f` |
| restarts repeatedly, `wowctl status` shows `OOMKilled=true` | memory limit too small for the bot count: lower `PLAYERBOTS_MAX_BOTS` or raise `WORLDSERVER_MEMORY` if the host has room ([PERFORMANCE.md](PERFORMANCE.md)) |
| crash loop right after an upgrade | read the log; roll back the image tag and restore the `pre-upgrade` backup if migrations ran ([UPSTREAM_UPDATES.md](UPSTREAM_UPDATES.md#rollback)) |
| map/vmap/mmap version errors after an upgrade | re-extract client data with the new `wow-tools` tag |
| `wowctl console …` prints nothing | the command's output appears in the log a little later: `WOWCTL_CONSOLE_WAIT=5 wowctl console …` |
| `wowctl: no wow stack found` | the `backup` container is not running, or several stacks run: `wowctl -p <project> …` |

## Logging in

| Symptom | Cause / fix |
|---|---|
| client: "Unable to connect" | `realmlist.wtf` address, SSH tunnel not running, or `AUTH_BIND_ADDRESS` not reachable from the client. On the VPS: `ss -ltn \| grep -E ':(3724\|8085)'` |
| login works, realm list shows realm *offline* or the realm cannot be entered | worldserver not running/healthy, or `REALM_ADDRESS` is not reachable from the client (e.g. `127.0.0.1` without forwarding port 8085 in the tunnel). `REALM_ADDRESS` must be the address the client uses for port 8085 |
| "incorrect account or password" | account names are case-insensitive, passwords max. 16 characters; reset with `wowctl account password <user>` |
| "account closed/banned" message after password typos | 5 wrong passwords → **IP** banned for 10 min (`AUTH_WRONG_PASS_*`). `wowctl console banlist ip`, then `wowctl console unban ip <ip>` |
| everyone is locked out at once (SSH-tunnel setup) | with ports bound to `127.0.0.1`, Docker's port proxy makes every tunnelled connection appear to come from the same internal gateway IP, so one IP ban affects all tunnel users. Unban as above; for tunnel-only setups consider `AUTH_WRONG_PASS_BAN_TYPE=1` (ban the account instead of the IP). VPN/public bindings keep the real client IP |
| "unable to validate game version" / disconnect at login | client is not 3.3.5a build 12340 |
| login allowed only for GMs | `REALM_ALLOWED_SECURITY_LEVEL` is > 0 (maintenance mode) |

## Bots and Auction House

| Symptom | Cause / fix |
|---|---|
| no bots online | `PLAYERBOTS_ENABLED`/`PLAYERBOTS_RANDOM_BOT_AUTOLOGIN` = 1? first start still creating them? `PLAYERBOTS_DISABLED_WITHOUT_REAL_PLAYER=1` and nobody online? `wowctl bots` |
| fewer bots than configured | bots log in gradually (`PLAYERBOTS_BOTS_PER_INTERVAL`); count changes take effect after a restart |
| server lags with bots | [PERFORMANCE.md](PERFORMANCE.md); reduce `PLAYERBOTS_MAX_BOTS` or `PLAYERBOTS_ACTIVE_ALONE_PERCENT` |
| "The command is not allowed, use init=auto instead." | intended (`PLAYERBOTS_AUTO_INIT_ONLY=1`) |
| Auction House empty | seller is off until `AHBOT_GUIDS` and `AHBOT_ENABLE_SELLER=true` are set ([PLAYERBOTS.md](PLAYERBOTS.md#auction-house)); first listings appear after the first sell cycle |

## Backups

| Symptom | Cause / fix |
|---|---|
| `backup` container unhealthy | last scheduled backup failed or is older than 30 h: `wowctl logs backup --tail 100` |
| `not enough free space` | free disk space or lower retention; the guard keeps `BACKUP_MIN_FREE_MB` free on purpose |
| `another backup or restore is running` | wait; a stale lock disappears with the process (it is an `flock`) |
| restore refuses: characters flagged online | stop the worldserver first (`wowctl restore` does that), `--force` only after a crash |
