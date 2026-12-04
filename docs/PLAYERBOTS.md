# Playerbots and the Auction House bot

The worldserver is built with [mod-playerbots](https://github.com/mod-playerbots/mod-playerbots) (pinned submodule,
see [ARCHITECTURE.md](ARCHITECTURE.md)). All bot logic runs inside the worldserver process; no external AI service,
API key or network connection is used.

## Honesty about population

Bots are AI-controlled characters on accounts with the reserved prefix `RNDBOT`. They show up in `/who`, chat,
guilds, the Dungeon Finder and battlegrounds like any character. This deployment does not disguise them:

- The default MOTD (`REALM_MOTD`) tells every player that many characters are Playerbots.
- `wowctl population` reports real players and bots **separately** (from the database). Use the real-player number
  if you ever publish an online count; never present bot counts as players.
- Usernames starting with the bot prefix cannot be created through `wowctl account create`.

## Kinds of bots

| Kind | What | Who controls it |
|---|---|---|
| Random bots | autonomous characters that level, quest, group, queue for LFG/BGs | the server |
| `addclass` bots | bots from a reserved pool (`PLAYERBOTS_ADDCLASS_ACCOUNTS` × 10 characters) that a player summons into their group | the player |
| Altbots | a player's **own** other characters, logged in as bots | that player |

## Initial configuration (first deployment)

| Setting | Variable | Default |
|---|---|---|
| Random bots online | `PLAYERBOTS_MIN_BOTS` / `PLAYERBOTS_MAX_BOTS` | 50 / 50 |
| Faction ratio | `PLAYERBOTS_ALLIANCE_RATIO` / `PLAYERBOTS_HORDE_RATIO` | 50 / 50 |
| Level range | `PLAYERBOTS_MIN_LEVEL` / `PLAYERBOTS_MAX_LEVEL` | 1 / 80 |
| `addclass` pool | `PLAYERBOTS_ADDCLASS_ACCOUNTS` | 10 accounts (100 characters) |
| Bots per login cycle | `PLAYERBOTS_BOTS_PER_INTERVAL` | 60 |
| Join Dungeon Finder / BG queues | `PLAYERBOTS_JOIN_LFG` / `PLAYERBOTS_JOIN_BG` | 1 / 1 |
| Bots start BGs on their own | `PLAYERBOTS_AUTO_JOIN_BG` | 0 |
| Activity when no real player is near | `PLAYERBOTS_ACTIVE_ALONE_PERCENT` | 10 % (upstream SmartScale on) |
| Bots only while a real player is online | `PLAYERBOTS_DISABLED_WITHOUT_REAL_PLAYER` | 0 |
| Non-GM gear initialisation | `PLAYERBOTS_AUTO_INIT_ONLY` | 1 (only `init=auto`) |
| Max bots per player | `PLAYERBOTS_MAX_ADDED_BOTS` | 40 |
| Free progression for altbots | `PLAYERBOTS_ALT_FREE_PROGRESSION` | 0 (off) |

Everything else is the upstream `playerbots.conf.dist` default; override other keys with `PLAYERBOTS_CONF_OVERRIDES`
(see [CONFIGURATION.md](CONFIGURATION.md)).

### Fairness defaults (no OP gear, no shortcuts)

- `AutoInitOnly = 1`: players can only gear their `addclass` bots with `init=auto`, which caps the bot at the player's
  own level and gear score. `init=epic` etc. remain GM-only.
- `addclass` bots are automatically re-initialised to the player's level/gear when the level differs by more than 3.
- `init`/`levelup` only work on `addclass` bots, never on a player's own characters.
- `PLAYERBOTS_ALT_FREE_PROGRESSION=0`: the `maintenance` and `autogear` commands would otherwise give a player's own
  alts (played as altbots) free bags, mounts, profession skill, spells, glyphs, gems/enchants, reputation,
  attunements, keyring and rare gear that stay on those characters. Consumables (food, ammo, reagents, potions),
  talents and pet upkeep remain available so altbots stay usable.
- Random bots' gear is limited by upstream defaults (`RandomGearQualityLimit = 3`, rare).

## First start

On the first worldserver start mod-playerbots creates `acore_playerbots`, the bot accounts (enough for
`PLAYERBOTS_MAX_BOTS` plus the `addclass` pool, 10 characters per account; `RandomBotAccountCount = 0` means
automatic) and their characters, then logs bots in gradually (`PLAYERBOTS_BOTS_PER_INTERVAL` per cycle). Expect a few
minutes before all 50 are online. Watch it with:

```bash
wowctl logs worldserver --since 10m | grep -i -E 'playerbot|randombot' | tail -n 40
wowctl bots
```

## Scaling (no rebuild needed)

Change `PLAYERBOTS_MIN_BOTS` and `PLAYERBOTS_MAX_BOTS` in Coolify, Deploy, and restart the worldserver gracefully
(`wowctl restart-world 120`). New accounts and characters are created automatically at the next start. Scale **one
step at a time** and watch the numbers for at least a day of normal play before the next step:

```bash
wowctl status    # CPU / memory of each container vs. its limit
wowctl info      # "Update time diff": world tick time in ms
```

| Step | Bots | Suggested limits to start from | Notes |
|---|---|---|---|
| 1 | 50 | defaults (`WORLDSERVER_CPUS=4`, `WORLDSERVER_MEMORY=6g`) | first deployment |
| 2 | 100 | defaults | |
| 3 | 200 | raise `WORLDSERVER_MEMORY` only if usage stays > 80 % of the limit | consider `DB_INNODB_BUFFER_POOL_SIZE=1536M` with `DB_MEMORY=3g` |
| 4 | 500 | needs measurements from step 3; likely more CPU and memory than a VPS shared with other apps should give | upstream default count; only with headroom on the host |

These are starting points, **not measured guarantees** — bot CPU/memory use depends heavily on how many bots are
active at once, their levels and zones, and real-player activity. Rules of thumb:

- The world tick ("Update time diff") should stay well below ~100 ms; players notice lag around 150–200 ms.
  SmartScale (upstream default) already reduces idle-bot activity between 50 and 200 ms.
- If the worldserver gets close to its memory limit it is OOM-killed **inside its container** (other apps are not
  affected) and restarts; raise `WORLDSERVER_MEMORY` or reduce bots.
- Keep `WORLDSERVER_MAP_THREADS` ≤ `WORLDSERVER_CPUS`.
- To save resources when nobody plays: `PLAYERBOTS_DISABLED_WITHOUT_REAL_PLAYER=1` (bots log in only while at least
  one real player is online).
- To reduce bots: lower both values and restart; surplus bots log out. Their accounts stay in the database (harmless).

With only 50 bots spread over levels 1–80, few bots share any one level bracket, so Dungeon Finder and battleground
queues will often not fill with bots alone. That improves with 100–200 bots.

## In-game commands

Commands for players (type in chat; `<name>` = character name):

| Command | Effect |
|---|---|
| `.playerbots bot add <name>` | log in one of **your own** characters as an altbot in your group |
| `.playerbots bot remove <name>` | log it out again |
| `.playerbots bot addclass <class>` | summon an `addclass` bot (`warrior paladin hunter rogue priest shaman mage warlock druid dk`) |
| `.playerbots bot init=auto <name>` | re-gear an `addclass` bot to match your level and gear |
| `.playerbots bot list` | list your bots |

Bots in your group are directed through party/whisper chat (for example `follow`, `stay`, `attack`); the full
command set is documented in the [mod-playerbots wiki](https://github.com/mod-playerbots/mod-playerbots/wiki).

Administration (GM level 2+ in game, or from the host):

```bash
wowctl bots                                       # real players vs bots + "playerbots rndbot stats"
wowctl console playerbots rndbot stats
wowctl console playerbots rndbot reload           # reload playerbots config
```

Upstream also offers destructive maintenance commands (`playerbots rndbot reset`, `clear`, or
`Playerbots.DeleteRandomBotAccounts = 1`) that delete or reset bot characters. Take a backup first; they are never
run automatically by this deployment.

## Auction House

[mod-ah-bot-plus](https://github.com/NathanHandley/mod-ah-bot-plus) is compiled in. Its seller lists items on the
Alliance, Horde and neutral auction houses; its buyer buys player auctions at fair prices, so player listings sell.
It needs one or more **ordinary characters** whose GUIDs it acts as. **Never use a Playerbots character** — upstream
warns that this will likely crash the server — and never a character someone plays.

### Enable it

1. Create a dedicated account: `wowctl account create ahbot` (no GM rights needed).
2. Log in once with a game client, create one character (e.g. "Auctioneer"), log out. Do not use it afterwards.
3. Find its GUID: `wowctl account info ahbot` → `character guid=<N> …`.
4. In Coolify set `AHBOT_GUIDS=<N>`, `AHBOT_ENABLE_SELLER=true`, `AHBOT_ENABLE_BUYER=true`, Deploy and restart the
   worldserver (`wowctl restart-world 60`).

### Economy defaults

| Variable | Default | Meaning |
|---|---|---|
| `AHBOT_MIN_ITEMS` / `AHBOT_MAX_ITEMS` | 1500 / 2500 | listings kept on each faction AH |
| `AHBOT_NEUTRAL_MIN_ITEMS` / `AHBOT_NEUTRAL_MAX_ITEMS` | 500 / 1000 | neutral (goblin) AH |
| `AHBOT_ITEMS_PER_CYCLE` | 75 | items listed per cycle |
| `AHBOT_SELL_CYCLE_MINUTES` / `AHBOT_BUY_CYCLE_MINUTES` | `3:10` / `5:15` | random interval between cycles |
| `AHBOT_MAX_ITEM_LEVEL` | 187 | item-level cap of listed items: no heroic-dungeon or raid-level gear for sale |
| `AHBOT_EPIC_GEAR_PROPORTION` | 1 | relative weight of epic weapons/armor (upstream 4/8) |

Prices come from the module's per-category/quality base prices and multipliers, raised to the item's vendor sell
price where that is higher (see `mod_ahbot.conf.dist`); the buyer does not overpay for vendor items and does not bid
against players (upstream defaults). Fine-tune with `AHBOT_CONF_OVERRIDES`, e.g.
`AuctionHouseBot.PriceMultiplier.Category.TradeGood = 1.2`.

## Limitations

- Bot behaviour is upstream mod-playerbots AI: good at levelling, questing and 5-player dungeons; raids and complex
  encounters with bots work only partially; bots can get stuck on terrain occasionally.
- Bots generate realistic-looking but artificial chat/guild activity; they are not people.
- Bot quality and performance change between mod-playerbots revisions — update deliberately
  ([UPSTREAM_UPDATES.md](UPSTREAM_UPDATES.md)).
- Nothing in this setup has been validated with a real game client yet (see the test status in the README).
