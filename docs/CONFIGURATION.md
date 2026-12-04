# Configuration

All configuration is done with **environment variables** (Coolify → Environment Variables, or `deploy/.env` for plain
compose). No `.conf` file is edited or mounted by hand. The complete list with defaults is
[`deploy/.env.example`](../deploy/.env.example); this page explains how it works and what the defaults are.

## How settings reach the servers

1. Each image contains the upstream reference files (`worldserver.conf.dist`, `authserver.conf.dist`,
   `dbimport.conf.dist`, `modules/playerbots.conf.dist`, `modules/mod_ahbot.conf.dist`).
2. On every container start the entrypoint renders fresh `.conf` files from them, then applies the free-form
   `*_CONF_OVERRIDES` (`Key = Value` lines).
3. At runtime AzerothCore looks up **`AC_<KEY>` environment variables before the file** for every core and module key
   (`Config.cpp`, `IniKeyToEnvVarKey`). The compose file maps the friendly variables (e.g. `RATE_XP_KILL`) to those
   names (e.g. `AC_RATE_XP_KILL` → `Rate.XP.Kill`).

Precedence: `AC_*` variable > `*_CONF_OVERRIDES` > upstream default.

To find the variable name for any key:

```bash
python3 deploy/tools/conf-key-to-env.py Playerbots.RandomBotMaps Rate.Drop.Money
# Playerbots.RandomBotMaps  ->  AC_PLAYERBOTS_RANDOM_BOT_MAPS
# Rate.Drop.Money           ->  AC_RATE_DROP_MONEY
```

`deploy/tests/check_conf_keys.py` (run in CI) fails the build if the compose file or Dockerfile uses an `AC_*` name
that does not correspond to a real key in the shipped `.conf.dist` files, so a typo cannot silently do nothing.

## Applying changes

| What changed | What to do |
|---|---|
| Game rules, Playerbots, AH bot, overrides | change the variable → **Deploy/Restart** in Coolify (only containers whose config changed are recreated). Graceful: `wowctl restart-world 60` after changing it. |
| Realm name/address/type, MOTD | change → Deploy (the `realm-config` one-shot writes them; authserver reads the realm list every 20 s) |
| Ports / bind addresses | change → Deploy (containers are recreated) |
| Resource limits | change → Deploy |
| Image version | `WOW_IMAGE_TAG` → Deploy (automatic pre-upgrade backup) |

## Defaults

### Realm

| Variable | Default | Key / target |
|---|---|---|
| `REALM_ID` | `1` | `acore_auth.realmlist.id`, `RealmID` |
| `REALM_NAME` | `Azeroth` | realm list |
| `REALM_ADDRESS` | `127.0.0.1` | address clients connect to for the world server |
| `REALM_LOCAL_ADDRESS` / `REALM_LOCAL_SUBNET_MASK` | `REALM_ADDRESS` / `255.255.255.0` | LAN clients |
| `REALM_TYPE` | `1` (PvP) | realm list icon **and** `GameType` |
| `REALM_TIMEZONE` | `1` | realm list category, `RealmZone` |
| `REALM_ALLOWED_SECURITY_LEVEL` | `0` | `1`–`3` = only GMs may log in (maintenance) |
| `REALM_MOTD` | notice that many characters are Playerbots | `acore_auth.motd`; `keep` = don't touch |

### Game rules

| Variable | Default | Keys |
|---|---|---|
| `MAX_PLAYER_LEVEL` / `START_PLAYER_LEVEL` | `80` / `1` | `MaxPlayerLevel`, `StartPlayerLevel` |
| `RATE_XP_KILL` | `3` | `Rate.XP.Kill` |
| `RATE_XP_QUEST` | `3` | `Rate.XP.Quest`, `Rate.XP.Quest.DF` (dungeon finder quests) |
| `RATE_XP_EXPLORE` | `3` | `Rate.XP.Explore` |
| `RATE_REPUTATION` | `1` | `Rate.Reputation.Gain` |
| `RATE_DROP_MONEY` | `1` | `Rate.Drop.Money` |
| `RATE_DROP_ITEMS` | `1` | all `Rate.Drop.Item.*` (poor … artifact, referenced) |
| `SKILL_GAIN_CRAFTING` / `SKILL_GAIN_GATHERING` | `1` / `1` | `SkillGain.Crafting`, `SkillGain.Gathering` |
| `RATE_HONOR` | `1` | `Rate.Honor` |

Everything not listed keeps the upstream default: both factions, Dungeon Finder, battlegrounds and arenas are enabled
in AzerothCore by default, there is no instant level-up, no starting gear beyond retail, and no shop.

### Playerbots, Auction House bot

See [PLAYERBOTS.md](PLAYERBOTS.md). Defaults: 50 random bots (min = max = 50), 50/50 faction ratio, levels 1–80,
10 `addclass` accounts, bots may join LFG and battleground queues, `AutoInitOnly=1`, altbot free progression off,
AH bot seller/buyer **off** until a dedicated character exists.

### Administration and logging (fixed in the compose file)

| Key | Value | Why |
|---|---|---|
| `Console.Enable` | `1` | console reachable only through `docker exec` (FIFO) |
| `SOAP.Enabled`, `Ra.Enable` | `0` | no network admin endpoints |
| `Playerbots.CommandServerPort` | `0` | the module's TCP command server is off |
| `Logger.playerbots` | `PLAYERBOTS_LOG_LEVEL` (4 = info), console | bot statistics appear in `docker logs` |
| `Updates.EnableDatabases` | `0` for game servers, `7` for db-import | only db-import migrates the core databases |
| `Playerbots.Updates.EnableDatabases` | `1` | mod-playerbots manages its own database |

Logs go to stdout (Coolify log view, `wowctl logs <service>`), rotated by Docker (5 × 20 MB per container), and the
servers' own log files to the `auth-logs` / `world-logs` volumes. Account passwords never appear in logs: accounts are
created through `wowctl`, which writes the SRP6 verifier directly and refuses password-bearing console commands.

### Free-form overrides

For keys without a dedicated variable use a multi-line override. (An extra `AC_*` variable typed into Coolify does
**not** reach the containers: Compose only passes variables that the compose file lists under `environment:`. To add a
permanent mapping, add the line to `deploy/docker-compose.yml` in a commit.)

```
WORLDSERVER_CONF_OVERRIDES=
  Rate.Rest.InGame = 1
  AllowTwoSide.Interaction.Guild = 0
PLAYERBOTS_CONF_OVERRIDES=
  Playerbots.RandomBotGuildCount = 10
```

Each line is `Key = Value`; leading/trailing blanks and `#` comment lines are ignored. An existing key is replaced in
place, a key that is not in the file is appended — and silently ignored by the server if it does not exist, so copy
key names from the `.conf.dist` files. The container log lists every applied key (`override applied: <key>`), never
the value.

### Resource limits

| Variable | Default | Notes |
|---|---|---|
| `WORLDSERVER_CPUS` / `WORLDSERVER_MEMORY` | `4` / `6g` | caps, not reservations |
| `WORLDSERVER_MAP_THREADS` | `4` | `MapUpdate.Threads`; keep ≤ `WORLDSERVER_CPUS` |
| `DB_CPUS` / `DB_MEMORY` | `2` / `2g` | |
| `DB_INNODB_BUFFER_POOL_SIZE` | `1G` | ≈ 50–60 % of `DB_MEMORY` |
| `DB_MAX_CONNECTIONS` | `200` | |
| `DB_INNODB_FLUSH_LOG_AT_TRX_COMMIT` | `1` | `2` = faster, may lose ~1 s of writes on a host crash |
| `AUTHSERVER_CPUS` / `AUTHSERVER_MEMORY` | `0.5` / `256m` | |
| `BACKUP_CPUS` / `BACKUP_MEMORY` | `1.0` / `512m` | |

Swap is disabled for every container (`memswap_limit` = `mem_limit`), so a runaway process is OOM-killed inside its
own container instead of pushing the host and the other applications into swap. See [PERFORMANCE.md](PERFORMANCE.md).
