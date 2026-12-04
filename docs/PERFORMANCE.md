# Performance and resource limits

The VPS (8 vCPU, 15.6 GB RAM) also runs other applications. The stack is therefore capped per container, the caps are
conservative, and nothing raises them automatically.

## Initial limits

| Service | CPU cap | Memory cap (= swap cap) | PIDs | Variables |
|---|---|---|---|---|
| worldserver | 4 | 6 GB | 1024 | `WORLDSERVER_CPUS`, `WORLDSERVER_MEMORY` |
| database (MySQL 8.4) | 2 | 2 GB (InnoDB buffer pool 1 GB) | 1024 | `DB_CPUS`, `DB_MEMORY`, `DB_INNODB_BUFFER_POOL_SIZE` |
| authserver | 0.5 | 256 MB | 256 | `AUTHSERVER_CPUS`, `AUTHSERVER_MEMORY` |
| backup | 1 | 512 MB | 256 | `BACKUP_CPUS`, `BACKUP_MEMORY` |
| db-init / db-import / realm-config / data-check (one-shot) | 1 / 1 / 0.25 / 0.5 | 512 MB / 1 GB / 128 MB / 256 MB | — | fixed |

- **Caps, not reservations.** Idle limits cost the other applications nothing. Worst case the stack can use ~7.5 CPUs
  of time when all services are busy at once, and at most ~8.8 GB RAM.
- Swap is disabled per container: a container that exceeds its memory cap is OOM-killed and restarted on its own,
  instead of slowing down the whole host.
- `MapUpdate.Threads = WORLDSERVER_MAP_THREADS` (4). Keep it ≤ the CPU cap.
- Compiling never happens on the VPS (CI builds the images). Client data extraction defaults to 2 CPUs / 4 GB.

If the other applications need more headroom, lower the caps (e.g. `WORLDSERVER_CPUS=3`, `WORLDSERVER_MEMORY=4g`,
`PLAYERBOTS_MAX_BOTS=50`) — the cost is lag under load, not instability of other apps.

## What to watch

```bash
wowctl status          # per-container CPU % and memory vs. cap, restarts, OOM kills
wowctl info            # "Update time diff" = last world tick in ms, plus the mean
wowctl bots            # real players vs bots, rndbot statistics
docker stats           # live view of everything on the host, incl. the other apps
free -h; uptime        # host memory and load
```

Guide values:

| Metric | Healthy | Act |
|---|---|---|
| World update time diff (`wowctl info`) | < 50 ms typical | sustained > 100 ms: fewer bots or more CPU; players feel lag at ~150–200 ms |
| worldserver memory | < 80 % of the cap after a day of uptime | raise the cap (if the host has room) or reduce bots |
| worldserver CPU | regularly below the cap | at the cap for long periods → update diff rises |
| MySQL memory | ~ buffer pool + 300–500 MB | OOM kills → raise `DB_MEMORY` (keep pool ≈ 50–60 %) |
| host `free -h` "available" | ≥ 2–3 GB | the other applications come first: lower caps |

Playerbots' SmartScale (upstream default on) automatically reduces the share of active idle bots when the world update
time rises above 50 ms and pauses non-essential bot activity at 200 ms — it protects the tick rate, but it does not
reduce memory.

## Scaling bots

See [PLAYERBOTS.md](PLAYERBOTS.md#scaling-no-rebuild-needed): change `PLAYERBOTS_MIN_BOTS`/`PLAYERBOTS_MAX_BOTS`
(50 → 100 → 200 → 500), restart the worldserver, measure for a day, then decide on the next step. The resource numbers
there are starting points, not measurements; measure on this host.

Levers, from cheapest to most expensive:

1. `PLAYERBOTS_DISABLED_WITHOUT_REAL_PLAYER=1` — no bot load while nobody plays.
2. `PLAYERBOTS_ACTIVE_ALONE_PERCENT` 10 → 5 — fewer bots simulated far away from players.
3. `PLAYERBOTS_MAX_BOTS` lower.
4. More CPU (`WORLDSERVER_CPUS`, then `WORLDSERVER_MAP_THREADS`) / memory — only if the host has room.

## Database tuning

Defaults are durable and moderate: `innodb_flush_log_at_trx_commit=1`, `innodb_io_capacity=500`, binary log disabled
(no replication; saves disk and I/O), `max_connections=200`. For many bots on slow disks,
`DB_INNODB_FLUSH_LOG_AT_TRX_COMMIT=2` reduces fsyncs considerably at the cost of up to ~1 s of writes on a host crash
(a container crash alone loses nothing).

## Disk

| What | Size (order of magnitude) |
|---|---|
| Images (5) | a few GB in total; old tags can be removed with `docker image rm` for specific tags (never a global prune on a shared host) |
| `db-data` volume | world DB ≈ 1–2 GB; characters/playerbots grow with bots and players |
| Client data | a few GB |
| Backups | per backup a few hundred MB compressed × 14 daily + 10 others |
| Logs | capped by Docker rotation (5 × 20 MB per container) + server log files in the log volumes |
