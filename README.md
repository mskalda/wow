# mskalda/wow — WotLK 3.3.5a realm with Playerbots

A self-hosted World of Warcraft: Wrath of the Lich King **3.3.5a (build 12340)** server based on
[AzerothCore](https://www.azerothcore.org/) (the
[mod-playerbots fork](https://github.com/mod-playerbots/azerothcore-wotlk), branch `Playerbot`) with autonomous
[Playerbots](https://github.com/mod-playerbots/mod-playerbots) and an
[Auction House bot](https://github.com/NathanHandley/mod-ah-bot-plus), packaged as Docker images and a Docker Compose
stack for **private** deployment with self-hosted [Coolify](https://coolify.io/).

> No Blizzard game client, game data or download links are part of this repository or its images. You need your own
> legally obtained 3.3.5a client; the server data is extracted from it on your own machine.

## Realm defaults

| | |
|---|---|
| Realm | **Azeroth**, PvP, both factions, max level 80, start level 1 |
| Rates | **3×** XP from kills, quests and exploration; **1×** reputation, gold, loot, professions, honor |
| Content | Dungeon Finder, battlegrounds and arenas enabled (AzerothCore defaults); no instant max level, no shop, no boosted gear |
| Playerbots | **50** random bots, 50/50 Alliance/Horde, levels 1–80, scalable to 100/200/500 by configuration; disclosed in the MOTD and reported separately from real players |
| Auction House | mod-ah-bot-plus, item level ≤ 187, off until a dedicated character is configured |
| Access | private by default: game ports bound to `127.0.0.1` (SSH tunnel) — VPN or restricted public access documented |
| Admin | `wowctl` on the host; no SOAP/RA/web admin, no public registration |
| Backups | daily, verified, 14 retained, weekly scratch restore test; restore only by explicit admin command |

## Quick start (Coolify)

1. On the VPS: `sudo install -d -m 0750 /srv/wow/backups && sudo install -d -m 0755 /srv/wow/client-data` and
   extract client data into `/srv/wow/client-data` ([docs/CLIENT_SETUP.md](docs/CLIENT_SETUP.md)).
2. Coolify → project **WoW** → new resource **AzerothCore** from `https://github.com/mskalda/wow`, branch `main`,
   build pack **Docker Compose**, base directory `/`, compose file `/deploy/docker-compose.yml`, no domains,
   auto-deploy off.
3. Environment: `WOW_IMAGE_TAG=sha-<12 hex>` (from a green CI run), `DB_ROOT_PASSWORD`, `DB_APP_PASSWORD`,
   `CLIENT_DATA_PATH=/srv/wow/client-data`, `BACKUP_PATH=/srv/wow/backups`.
4. Deploy, then on the VPS: `wowctl status`, `wowctl account create <name>`.
5. Client: `set realmlist 127.0.0.1` + `ssh -N -L 3724:127.0.0.1:3724 -L 8085:127.0.0.1:8085 user@vps`.

Full procedure: **[docs/COOLIFY_DEPLOYMENT.md](docs/COOLIFY_DEPLOYMENT.md)**. Without Coolify: `cd deploy && cp
.env.example .env` (fill in), `docker compose up -d`.

## Documentation

| | |
|---|---|
| [ARCHITECTURE.md](docs/ARCHITECTURE.md) | images, services, start order, databases, privileges, hardening, pinned revisions |
| [COOLIFY_DEPLOYMENT.md](docs/COOLIFY_DEPLOYMENT.md) | step-by-step deployment, storage, ports, networks, health checks, VPN/firewall/Docker vs. UFW |
| [CONFIGURATION.md](docs/CONFIGURATION.md) | how configuration works (`AC_*` env, overrides), all defaults |
| [PLAYERBOTS.md](docs/PLAYERBOTS.md) | bot configuration, fairness defaults, scaling 50→500, commands, Auction House bot |
| [CLIENT_SETUP.md](docs/CLIENT_SETUP.md) | client data extraction, realmlist, SSH tunnel, account commands |
| [BACKUP_RESTORE.md](docs/BACKUP_RESTORE.md) | schedule, verification, restore, offsite copies, disaster recovery |
| [UPSTREAM_UPDATES.md](docs/UPSTREAM_UPDATES.md) | updating core/modules, releases, rollback, CI costs, private repo + licensing |
| [PERFORMANCE.md](docs/PERFORMANCE.md) | resource limits, what to monitor, tuning |
| [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) | common errors and fixes |
| [modules/CUSTOM_MODULES.md](modules/CUSTOM_MODULES.md) | adding custom modules later |

## Administration cheat sheet

```bash
wowctl status | info | population | bots          # health/limits, uptime + update time, players vs bots
wowctl account create <user> [--gm 0-3]            # password is prompted, never on the command line
wowctl account password <user> | gm <user> <0-3> | list | info <user>
wowctl announce "Restart in 10 minutes"
wowctl save                                        # save all characters
wowctl restart-world 300                           # graceful restart with in-game countdown
wowctl stop-world 300 / start-world                # graceful shutdown / start again
wowctl backup | backups | verify-backup latest --restore-test
wowctl restore <backup-name>                       # explicit, typed confirmation, safety backup first
wowctl console <command>                           # any worldserver console command
```

## Repository layout

Upstream AzerothCore is unchanged; everything for this deployment is in `deploy/` (compose, Dockerfile, scripts,
tests), `docs/`, `.github/workflows/wow-images.yml` and two pinned submodules in `modules/`. See
[ARCHITECTURE.md](docs/ARCHITECTURE.md#repository-layout-additions).

## Verification status

Every push to `main` runs [wow-images](https://github.com/mskalda/wow/actions/workflows/wow-images.yml): lint,
unit tests, config-key check, repository secret scan, compose validation, image build, then
`deploy/tests/stack-test.sh` — about 110 checks against the freshly built images on a GitHub runner with Docker,
**without client data and without a game client**. Images are pushed only if every check passes. Results of a run are
in its job summary and the `stack-test-*` artifact.

Latest verified build: commit `93980b3f0` —
[run 47244299384](https://github.com/mskalda/wow/actions/runs/47244299384): **107 of 107** stack-test checks passed,
images `sha-93980b3f0e87` published (public on GHCR).

**Tested** = executed and passed · **Partial** = parts executed · **Untested** = not executed yet (needs client data,
a real WoW client or the VPS).

| # | Acceptance check | Status | Evidence / gap |
|---|---|---|---|
| 1 | Git repository and submodules configured | Tested | submodules pinned in git, CI checks out recursively |
| 2 | Core and Playerbots revisions compatible | Partial | core + mod-playerbots + mod-ah-bot-plus compile and link together; module SQL applies; not run with a live world |
| 3 | Docker Compose configuration valid | Tested | prod + dev overlay validated; refuses to start without secrets |
| 4 | Docker images build | Tested | all 5 images built in CI (cold build ≈ 65 min compile) |
| 5 | Database initialisation succeeds | Tested | db-init/db-import/realm-config exit 0, table counts, module SQL rows, least-privilege user |
| 6 | Required game data detected correctly | Partial | missing data is detected and blocks the worldserver; a complete data set has not been checked |
| 7 | AuthServer starts | Tested | healthy; real SRP6 logins with a protocol-level test client |
| 8 | WorldServer starts | **Untested** | binary runs, config renders; a full start needs client data |
| 9 | Playerbots module loads | Partial | compiled in, config rendered, SQL applied; runtime load needs the worldserver |
| 10 | Random bots initialise and log in | **Untested** | needs a running worldserver |
| 11 | Game ports listen on the intended interface | Partial | authserver published on `127.0.0.1:3724` only and listens on 3724 only; worldserver uses the same mechanism but was not started |
| 12 | Database ports not publicly exposed | Tested | no published DB port; backend network has no internet; app user cannot read `mysql.user` or create databases |
| 13 | Normal player account can be created | Tested (protocol) | `wowctl account create`, login + realm list with the test client; not with a real client |
| 14 | Realm advertises the correct reachable address | Partial | realm row `Azeroth / 127.0.0.1:8085 / PvP / build 12340` in `acore_auth`; the test client receives realm *Azeroth* in the realm list; reachability from a real client untested |
| 15 | Data survives container restarts | Tested | database and authserver restarted; accounts still log in |
| 16 | Data survives redeployment | Tested | `compose up` again: one-shots re-run, data intact; revision change → automatic pre-upgrade backup |
| 17 | Backups created and validated | Tested | backup, checksums, scratch restore test, corruption detection, retention, explicit restore with safety backup |
| 18 | CPU and memory limits applied | Tested | exact limits on every started container; cgroup `memory.max`/`cpu.max` verified; worldserver not started in CI |
| 19 | No production secrets in Git | Tested | repository scan in CI; test passwords absent from all container logs and backup manifests |
| 20 | Existing VPS applications unaffected | **Untested** | no access to the VPS from here; by design: per-container caps, `127.0.0.1` ports, own networks, no host changes |

**Manual acceptance tests after deploying** (they need the VPS, your client data and a 3.3.5a client):

1. `wowctl status`: database, authserver, backup healthy; `wowctl logs data-check` ends with "client data check passed".
2. worldserver becomes healthy (≤ 20 min on first start); `wowctl info` shows uptime and update time.
3. `wowctl bots` shows about 50 online bots, split roughly 50/50 by faction, a few minutes after the first start.
4. With the SSH tunnel and `set realmlist 127.0.0.1`: log in, see realm *Azeroth*, create a character, enter the world.
5. In game: bots visible (`/who`), `.playerbots bot addclass warrior` joins your group, Dungeon Finder queue works.
6. Auction House bot: set it up ([PLAYERBOTS.md](docs/PLAYERBOTS.md#auction-house)), listings appear.
7. From another machine, ports 3724/8085 of the VPS are **not** reachable (unless you opened them on purpose).
8. `wowctl backup && wowctl verify-backup latest --restore-test` on the VPS; `wowctl restart-world 60` and log in again.
9. `docker stats` / `free -h`: the other applications keep their usual resources and response times.

## License and credits

AzerothCore and mod-playerbots are licensed under GPL-2.0; some files of mod-ah-bot-plus carry AGPL-3.0 headers.
This repository keeps all upstream licenses and notices; see
[UPSTREAM_UPDATES.md](docs/UPSTREAM_UPDATES.md#private-repository) for what that means for distribution.
World of Warcraft® is a trademark of Blizzard Entertainment, Inc.; this project is not affiliated with or endorsed by
Blizzard.

Credits: the [AzerothCore](https://github.com/azerothcore/azerothcore-wotlk) team and contributors,
[mod-playerbots](https://github.com/mod-playerbots) contributors, and
[NathanHandley](https://github.com/NathanHandley/mod-ah-bot-plus) for mod-ah-bot-plus.
