# Deploying with Coolify

Target: self-hosted Coolify v4 on the Ubuntu 24.04 VPS (8 vCPU, 15.6 GB RAM), shared with other applications.
The stack is deployed with Coolify's **Docker Compose** build pack from `deploy/docker-compose.yml`. Coolify pulls
prebuilt images from GHCR; nothing is compiled on the VPS.

> Items marked **(verify)** depend on Coolify version details that could not be tested from here. Check them once
> on your instance after the first deployment.

## 0. Before you start

Run these **read-only** checks on the VPS (SSH) so the new stack cannot collide with the existing applications:

```bash
free -h; nproc; df -h /                       # what the other apps already use
docker stats --no-stream                       # current per-container CPU / memory
ss -ltnp | grep -E ':(3724|8085)\b' || echo "ports 3724/8085 free"
docker network ls; docker volume ls | grep -i wow || true
```

The default limits of this stack (all caps, nothing reserved) are 4 CPU / 6 GB for the worldserver, 2 CPU / 2 GB for
MySQL, 0.5 CPU / 256 MB for the authserver, 1 CPU / 512 MB for the backup service. If the other applications already
use more than ~6 GB RAM, lower `WORLDSERVER_MEMORY`/`DB_MEMORY` before the first deployment
(see [PERFORMANCE.md](PERFORMANCE.md)). Limits are never raised automatically.

## 1. Prepare host directories (one time, on the VPS)

```bash
sudo install -d -m 0750 /srv/wow /srv/wow/backups      # backups (written by the root-run ops container)
sudo install -d -m 0755 /srv/wow/client-data           # extracted client data (read-only for the game)
```

Use a separate disk/mount for `/srv/wow/backups` if you have one. Absolute paths are required in Coolify: relative
paths like `./backups` would resolve inside Coolify's per-deployment directory.

Then extract the server data from **your own** WoW 3.3.5a (12340) client into `/srv/wow/client-data` —
see [CLIENT_SETUP.md](CLIENT_SETUP.md). The worldserver refuses to start until this data is present and complete
(`data-check` service). You can deploy before the data is ready: database, authserver and backups will run and the
worldserver waits.

## 2. Make the images pullable

The images are pushed to `ghcr.io/mskalda/wow-{worldserver,authserver,db-import,tools,ops}` by GitHub Actions. As of
the first published build (2026-12-04) all five packages are **public** (they inherited the repository's visibility;
an anonymous pull works), so no registry login is needed. Check at <https://github.com/mskalda?tab=packages> if you
ever change the repository or package visibility.

- **Public packages** (simplest; the images contain only open-source GPL/AGPL code and no Blizzard data): nothing to do.
- **Private packages**: on the VPS, log the Docker daemon user Coolify uses (root) in to GHCR with a classic personal
  access token that has only `read:packages`:

  ```bash
  sudo docker login ghcr.io -u mskalda      # paste the read:packages token when prompted
  ```

  (Coolify v4 also offers registry credentials per server in some versions — **(verify)**.)

## 3. Create the resource

1. Coolify → **Projects** → create project **WoW** (or use an existing one) → environment *production*.
2. **+ New** → **Public Repository** (the repository is public; use *Private Repository (GitHub App)* if you made it
   private, see [UPSTREAM_UPDATES.md](UPSTREAM_UPDATES.md#private-repository)).
3. Repository URL `https://github.com/mskalda/wow`, branch **`main`**.
4. Build Pack: **Docker Compose**.
5. Base Directory: **`/`** — Docker Compose Location: **`/deploy/docker-compose.yml`**.
6. Name the resource **AzerothCore**.
7. Leave **all domain fields empty** for every service. The game uses raw TCP protocols (3724, 8085) that must not
   go through Coolify's HTTP reverse proxy; the compose file publishes them directly.
8. Leave *Connect to Predefined Network* **off** (it would attach the stack to the network shared with other apps).
9. Turn **Auto Deploy off** (Settings / Advanced) — deploy deliberately, after the CI run for the commit is green.

## 4. Environment variables

Coolify lists every `${VAR}` from the compose file. Set at least:

| Variable | Value |
|---|---|
| `WOW_IMAGE_TAG` | `sha-<12 hex>` from the green CI run (Actions → wow-images → summary "Images") |
| `DB_ROOT_PASSWORD` | new random secret, e.g. `openssl rand -base64 33 \| tr -d '/+=' \| cut -c1-40` |
| `DB_APP_PASSWORD` | another random secret (≥ 16 chars, **no `;`**) |
| `CLIENT_DATA_PATH` | `/srv/wow/client-data` |
| `BACKUP_PATH` | `/srv/wow/backups` |
| `REALM_ADDRESS` | address the *client* uses to reach port 8085 (see "Network access"); default `127.0.0.1` |

Everything else has working defaults; all options are listed with their defaults in
[`deploy/.env.example`](../deploy/.env.example) and explained in [CONFIGURATION.md](CONFIGURATION.md).

- Mark the two passwords as secrets/locked if your Coolify version offers it.
- The variables are runtime variables; none of them is needed at build time (nothing is built on the VPS).
- Multi-line values (`*_CONF_OVERRIDES`) need Coolify's *multiline* option.
- **Never change `DB_ROOT_PASSWORD` after the first deployment** — MySQL stores it in the data volume on first start.
  `DB_APP_PASSWORD` *can* be rotated: `db-init` re-applies it to the `acore` user on each deployment.

## 5. Deploy

Click **Deploy**. What happens (watch the per-service logs in Coolify):

1. `database` starts and becomes healthy (≈ 30 s on first start).
2. `db-init` creates the databases and the `acore` user (seconds).
3. `db-import` creates and fills `acore_world` etc. — **first deployment: 5–20 minutes**, later deployments only apply
   new updates. `docker compose up` waits for it, so the Coolify deployment log looks idle meanwhile.
4. `realm-config` writes realm *Azeroth* and the MOTD.
5. `data-check` validates the client data. If it fails, the worldserver is not started; fix the data and redeploy.
6. `authserver`, `backup` start; `worldserver` starts, loads maps, and mod-playerbots creates `acore_playerbots`, the
   bot accounts and characters on its **first** start (several minutes for 50 bots). Its health check allows 20 min.

If Coolify reports a deployment timeout while `db-import` is still running, wait until `db-import` has exited
(`docker ps -a`), then click Deploy again — every step is idempotent. **(verify)** your instance's deployment timeout.

**Status display (verify):** `db-init`, `db-import`, `realm-config` and `data-check` are one-shot containers that exit
with code 0 by design. Depending on the Coolify version the resource may be displayed as *degraded / exited* because
of them although everything works. Judge the state with `wowctl status` (below) or the health of `database`,
`authserver`, `worldserver` and `backup`. (Coolify's custom `exclude_from_hc` key is not used because it makes the
file invalid for plain `docker compose`.)

## 6. After the first deployment

Install the admin CLI on the VPS (it only needs the docker CLI):

```bash
curl -fsSLo /tmp/wowctl https://raw.githubusercontent.com/mskalda/wow/main/deploy/bin/wowctl
less /tmp/wowctl                                    # read it before installing
sudo install -m 0755 /tmp/wowctl /usr/local/bin/wowctl
wowctl status
```

`wowctl` finds the stack through its compose labels (Coolify names containers `<service>-<uuid>`). Use
`wowctl -p <coolify-resource-uuid> …` if more than one copy of the stack runs on the host.

Create your own accounts (passwords are prompted, never typed on the command line):

```bash
wowctl account create myname              # player account
wowctl account create myadmin --gm 3      # administrator account (separate from your player account)
wowctl info                               # uptime, players, world update time
wowctl bots                               # real players vs. Playerbots, rndbot statistics
```

Then verify the deployment:

```bash
P=$(docker ps --filter label=com.docker.compose.service=backup --format '{{.Label "com.docker.compose.project"}}')
svc() { docker ps -aq --filter "label=com.docker.compose.project=$P" --filter "label=com.docker.compose.service=$1"; }
wowctl status                             # all long-running services healthy; limits as configured
docker port "$(svc authserver)"           # -> 127.0.0.1:3724 (or your VPN IP)
docker port "$(svc database)"             # -> nothing (not published)
wowctl backup && wowctl verify-backup latest --restore-test
```

### Verify Coolify-specific behaviour once (verify)

```bash
# (P and svc from above)
docker ps -a --filter "label=com.docker.compose.project=$P" --format 'table {{.Names}}\t{{.Status}}'
for s in db-init db-import realm-config data-check; do
  docker inspect -f "$s restart={{.HostConfig.RestartPolicy.Name}}" "$(svc "$s")"
done                                       # expect "no" for all four
docker inspect -f '{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}' "$(svc database)"
```

- The one-shot services must keep restart policy `no`.
- Coolify attaches every service to an additional per-resource network (named after the resource UUID). That network
  is not shared with other applications, but it is not `internal`, so in Coolify the database container has outbound
  network access that the plain-compose deployment does not. It is still not published on any host port.

## Reference

### Persistent storage

| Mount | Type | Used by | Content |
|---|---|---|---|
| `db-data` → `/var/lib/mysql` | named volume (Coolify prefixes it with the resource UUID) | database | **all game data** |
| `BACKUP_PATH` → `/backups` | host bind mount, e.g. `/srv/wow/backups` | db-init, backup | backups, deployed-revision marker |
| `CLIENT_DATA_PATH` → `/azerothcore/env/dist/data` (read-only) | host bind mount, e.g. `/srv/wow/client-data` | data-check, worldserver | extracted client data |
| `auth-logs`, `world-logs` → `/azerothcore/env/dist/logs` | named volumes | authserver, worldserver | server log files |

Rendered `.conf` files are recreated on every container start and are not persisted on purpose.

### Ports

| Service | Container port | Host binding (default) | Variables |
|---|---|---|---|
| authserver | 3724/tcp | `127.0.0.1:3724` | `AUTH_BIND_ADDRESS`, `AUTH_PUBLIC_PORT` |
| worldserver | 8085/tcp | `127.0.0.1:8085` | `WORLD_BIND_ADDRESS`, `WORLD_PUBLIC_PORT` (also written to the realm list) |
| database | 3306/tcp | **not published** | — |

No SOAP (7878), RA (3443) or Playerbots command-server port is opened.

### Networks

| Network | Members | Notes |
|---|---|---|
| `backend` (`internal: true`) | all services | DB traffic; no outbound internet in plain Compose |
| `edge` | authserver, worldserver | only to make published ports work |
| Coolify's per-resource network | all services (added by Coolify) | see "Verify Coolify-specific behaviour" |

### Health checks

| Service | Check | Timing |
|---|---|---|
| database | `mysqladmin ping` over TCP | every 10 s, start period 120 s |
| authserver | TCP connect to 3724 | every 30 s, start period 60 s |
| worldserver | TCP connect to 8085 (opens only after maps, DBs and scripts are loaded) | every 30 s, start period **1200 s** |
| backup | `wow-backup-health` (last scheduled backup OK and < 30 h old) | every 5 min |
| one-shot services | exit code 0 = success; the next service waits for it | — |

### Compose features used (check against your Coolify version)

`depends_on` with `condition: service_healthy` / `service_completed_successfully`, `healthcheck.start_interval`
(Docker Engine ≥ 25; the VPS has 29.1), required variables `${VAR:?}`, defaults `${VAR:-x}`, YAML anchors/`x-`
extension fields, `networks.<name>.internal`, `cpus`, `mem_limit`, `memswap_limit`, `pids_limit`, `ulimits`,
`cap_drop`, `security_opt`, `stop_grace_period`, `restart: "no"` on one-shot services. All are standard Compose
Specification features supported by Docker Compose 5.x on the VPS; Coolify v4 passes them through to
`docker compose`. **(verify)** after the first deployment with the checks in the previous section — in particular
that the one-shot services kept `restart: no` and the containers carry the configured limits (`wowctl status`).

## Network access

Game traffic is plain TCP: auth on 3724, world on 8085. The client first asks the authserver for the realm list and
then connects to `REALM_ADDRESS:WORLD_PUBLIC_PORT` exactly as stored in the realm list, so **`REALM_ADDRESS` must be the
address under which the player's client reaches port 8085**.

### Option A — SSH tunnel (default, nothing exposed)

Defaults: ports bound to `127.0.0.1`, `REALM_ADDRESS=127.0.0.1`. On the player's PC:

```bash
ssh -N -L 3724:127.0.0.1:3724 -L 8085:127.0.0.1:8085 user@your-vps
```

and `set realmlist 127.0.0.1` in the client. Good for you and a few trusted people with SSH access.

### Option B — VPN (recommended for friends)

Run WireGuard or Tailscale on the VPS and the players' PCs. Set
`AUTH_BIND_ADDRESS`, `WORLD_BIND_ADDRESS` and `REALM_ADDRESS` to the **VPS's VPN IP** (e.g. `100.x.y.z` for Tailscale,
`10.8.0.1` for a typical WireGuard setup) and redeploy. Docker can only bind to an address that exists when the
container starts: make sure the VPN interface comes up before Docker (a reboot test is worthwhile).

### Option C — public internet (not the default; decide deliberately)

Set the bind addresses to `0.0.0.0` (or the public IP) and `REALM_ADDRESS` to the public host name/IP. Before doing so:

- **UFW does not protect published Docker ports.** Docker inserts its own iptables rules (nat `PREROUTING` → `DOCKER`
  chain, filter `FORWARD`), which bypass UFW's `INPUT` rules. Filtering must happen in the `DOCKER-USER` chain (or by
  binding to a specific address as above). Example to allow only two source addresses — a host firewall change you
  must make and persist yourself (e.g. with `iptables-persistent`), adapt the interface name:

  ```bash
  for p in 3724 8085; do
    m=(-i eth0 -p tcp -m conntrack --ctorigdstport "$p" --ctdir ORIGINAL)
    sudo iptables -I DOCKER-USER "${m[@]}" -j DROP
    sudo iptables -I DOCKER-USER "${m[@]}" -s 203.0.113.10 -j ACCEPT    # friend 1
    sudo iptables -I DOCKER-USER "${m[@]}" -s 198.51.100.20 -j ACCEPT   # friend 2
  done
  ```

- The authserver bans an IP for 10 minutes after 5 wrong passwords (`AUTH_WRONG_PASS_*`); 3.3.5a's login protocol is
  not encrypted beyond SRP6 and the world connection uses the old header encryption only — treat public exposure as
  acceptable for a hobby realm, not as a hardened service.
- Account registration stays manual (`wowctl account create`); there is no public registration page.

## Updating, rolling back, stopping

- **Update**: wait for the CI run of the new commit to be green, set `WOW_IMAGE_TAG` to its `sha-…` tag, Deploy.
  `db-init` takes an automatic `pre-upgrade` backup when the revision changes.
  Details: [UPSTREAM_UPDATES.md](UPSTREAM_UPDATES.md).
- **Rollback**: set `WOW_IMAGE_TAG` back to the previous tag and Deploy. If the new version already ran database
  migrations, restore the `pre-upgrade` backup (see [BACKUP_RESTORE.md](BACKUP_RESTORE.md)) — AzerothCore has no
  down-migrations.
- **Graceful stop**: `wowctl stop-world 300` (5-minute in-game countdown, saves everyone) before stopping the resource
  in Coolify. Coolify's stop uses each service's `stop_grace_period` (worldserver 300 s), which also saves players.
- **Deleting the resource**: Coolify may offer to delete volumes; the `db-data` volume **is the game database**. Take
  and copy a backup first.

## Running without Coolify

```bash
cd deploy && cp .env.example .env && chmod 600 .env   # fill in the REQUIRED values
docker compose pull && docker compose up -d
```

`docker-compose.dev.yml` builds the images locally instead (`docker compose -f docker-compose.yml -f
docker-compose.dev.yml build`); keep `BUILD_JOBS` low on a shared host.
