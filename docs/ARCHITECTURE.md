# Architecture

This repository is a fork of [mod-playerbots/azerothcore-wotlk](https://github.com/mod-playerbots/azerothcore-wotlk)
(branch `Playerbot`), the AzerothCore fork that carries the core hooks `mod-playerbots` needs. Everything added for
this deployment lives in `deploy/`, `docs/`, `.github/workflows/wow-images.yml` and this file set; the C++ core is
unchanged, so upstream updates merge cleanly (see [UPSTREAM_UPDATES.md](UPSTREAM_UPDATES.md)).

## Pinned revisions

| Component | Source | Revision |
|---|---|---|
| Core (AzerothCore, Playerbot branch) | `mod-playerbots/azerothcore-wotlk` | `45aabaa60ce2ec7f545a01ca5f5cc85ebcc958b8` (merge base of `main`) |
| mod-playerbots | submodule `modules/mod-playerbots` | `86d1a19c774a181354556706c8cb5a34fa0b5ac2` |
| mod-ah-bot-plus | submodule `modules/mod-ah-bot-plus` | `f685832994c825f90aa5a3dc0e1620aa568e875b` |
| MySQL | `mysql:8.4.11` (LTS) | `sha256:0f51e63e537a1f176423fa03ef559aabe6fa4372a53160a44bc7e75da7d15364` |
| Ubuntu (build/runtime base) | `ubuntu:noble-20261110` (24.04) | `sha256:73b999393d07f2bf65a40373778a44dc9a6d54ad7718d29247d8ff9413c4d6a8` |

Submodule revisions are recorded in git (`git submodule status`), so a given commit of this repository always builds
the same module versions. Nothing floats on `latest`.

## Build and release flow

```
push to main ──► GitHub Actions "wow-images"
                   validate: shellcheck, python unit tests (SRP6), config-key check, compose validation
                   images:   build 5 images from deploy/docker/Dockerfile (ccache-backed)
                             └─► deploy/tests/stack-test.sh against the fresh images (no client data)
                             └─► only if every check passed: push to ghcr.io/mskalda/wow-*:sha-<12 hex>
Coolify ──► git pull of deploy/docker-compose.yml ──► docker compose pull/up with WOW_IMAGE_TAG
```

The VPS never compiles anything: a full AzerothCore build needs several CPU-hours and would compete with the other
applications on the host. Coolify only pulls prebuilt, tested images.

## Images

All images are built from `deploy/docker/Dockerfile` (multi-stage, build context = repository root).

| Image | Contents | Runs as |
|---|---|---|
| `ghcr.io/mskalda/wow-worldserver` | worldserver with mod-playerbots + mod-ah-bot-plus (statically linked modules), `.conf.dist` files, mod-playerbots SQL tree | uid 1000 |
| `ghcr.io/mskalda/wow-authserver` | authserver | uid 1000 |
| `ghcr.io/mskalda/wow-db-import` | dbimport + core and module SQL | uid 1000 |
| `ghcr.io/mskalda/wow-tools` | map/vmap/mmap extractors (run by hand against **your own** client) | uid of the caller |
| `ghcr.io/mskalda/wow-ops` | MySQL 8.4 client + bash/python ops scripts: DB bootstrap, realm config, backups, restore, accounts, population | root (no game-server access) |

Tags: `sha-<first 12 hex of the commit>` (immutable, use in production), `main` (moving, newest tested build — never
use in production), `vX.Y.Z` for release tags. No image contains Blizzard data; client data is mounted read-only at
runtime from a host directory you create yourself.

## Services (deploy/docker-compose.yml)

```
                 ┌──────────── edge network (published ports only) ────────────┐
 WoW client ──► 127.0.0.1:3724 / VPN-IP:3724 ──► authserver                     │
            └─► 127.0.0.1:8085 / VPN-IP:8085 ──► worldserver ◄── client-data (ro)│
                 └──────────────────────────────────────────────────────────────┘
                 ┌──────────── backend network (internal: no internet) ─────────┐
                 │ database (MySQL 8.4) ◄── authserver, worldserver,            │
                 │                         db-init, db-import, realm-config,    │
                 │                         data-check, backup                   │
                 └──────────────────────────────────────────────────────────────┘
```

Start order on every deploy (all one-shot steps are idempotent):

| # | Service | Kind | What it does |
|---|---|---|---|
| 1 | `database` | long-running | MySQL 8.4; volume `db-data`; not published on any host port |
| 2 | `db-init` | one-shot | creates the 4 databases if missing (never drops), creates/updates the least-privilege user `acore`, takes a **pre-upgrade backup** when the image revision changed and data exists |
| 3 | `db-import` | one-shot | AzerothCore `dbimport`: creates/updates `acore_auth`, `acore_world`, `acore_characters` incl. module SQL (`mod-playerbots`, `mod-ah-bot-plus`) |
| 4 | `realm-config` | one-shot | upserts the realm row (`acore_auth.realmlist`) and the MOTD from environment variables |
| 5 | `data-check` | one-shot | verifies the mounted client data (dbc/maps/vmaps/mmaps) before the worldserver may start |
| 6 | `authserver` | long-running | login server, TCP 3724 |
| 7 | `worldserver` | long-running | game server, TCP 8085; mod-playerbots creates/updates `acore_playerbots` itself at start |
| 8 | `backup` | long-running | daily verified backups, retention, weekly scratch restore test; also the container `wowctl` uses for SQL-based admin |

`docker compose up` waits for each dependency condition (`service_healthy` / `service_completed_successfully`), so a
failed migration or missing client data stops the rollout **before** a game server starts against a half-migrated
database.

## Databases and privileges

| Database | Owner of the schema | Used by |
|---|---|---|
| `acore_auth` | dbimport | authserver, worldserver, ops |
| `acore_world` | dbimport | worldserver |
| `acore_characters` | dbimport | worldserver, ops |
| `acore_playerbots` | mod-playerbots' own updater (worldserver start) | worldserver |

- MySQL `root` is used only by `db-init` (and the MySQL container). Its password reaches no other service.
- All game services use the user `acore` (password `DB_APP_PASSWORD`), granted `ALL` on exactly these four
  databases plus their four `wowverify_<db>` scratch twins used by restore tests. No global privileges, no
  `GRANT OPTION`, no `FILE`.
- MySQL runs with `--skip-name-resolve` and is reachable only on the internal `backend` network.

## Administration paths

There is **no network administration endpoint**: SOAP and Remote Access (RA) are disabled
(`AC_SOAP_ENABLED=0`, `AC_RA_ENABLE=0`) and the Playerbots command server port is forced to `0`.

- `deploy/bin/wowctl` (host script, needs only the docker CLI) finds the stack by its compose labels — works with
  Coolify's generated container names — and:
  - sends console commands to the worldserver through a FIFO inside the container (`docker exec`), which is only
    reachable by someone who already has Docker access on the host;
  - runs SQL-based tools (accounts, backups, population) in the `backup` container.
- Passwords are read from the terminal/stdin and never placed on command lines, in console history or in logs;
  `wow-console` refuses `account create` / `account set password` for that reason.

## Hardening summary

| Control | Where |
|---|---|
| Ports bound to `127.0.0.1` by default | `AUTH_BIND_ADDRESS`, `WORLD_BIND_ADDRESS` |
| DB not published, `backend` network `internal: true` | compose `networks` |
| Non-root game processes (uid 1000), `cap_drop: [ALL]`, `no-new-privileges` | compose / Dockerfile |
| CPU, memory, swap and PID limits on every service | compose `cpus`, `mem_limit`, `memswap_limit`, `pids_limit` |
| Core dumps disabled (`ulimits: core: 0`) | game servers |
| Log rotation (json-file, 5 × 20 MB per container) | `x-logging` |
| No `docker.sock` mounts, no privileged containers, no host networking | compose |
| Brute-force protection on the authserver (IP ban after 5 wrong passwords, 10 min) | `AUTH_WRONG_PASS_*` |
| Secrets only via environment; `.env*` gitignored and excluded from the build context | `.gitignore`, `Dockerfile.dockerignore` |

## Repository layout (additions)

```
deploy/
  docker-compose.yml        production stack (Coolify uses this file)
  docker-compose.dev.yml    overlay that builds the images locally instead of pulling them
  .env.example              every supported variable, no secrets
  bin/wowctl                host-side admin CLI
  docker/Dockerfile         all image targets
  docker/runtime/           entrypoint (config rendering, data checks, console FIFO), wow-console
  docker/ops/               ops scripts (bootstrap, realm, backup, restore, accounts, population)
  docker/tools/             client data extraction wrapper
  tests/                    stack integration test, SRP6 unit tests, auth protocol probe, config-key check
  tools/conf-key-to-env.py  config key -> AC_* environment variable name
docs/                       this documentation
.github/workflows/wow-images.yml
```
