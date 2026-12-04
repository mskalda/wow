# Client setup and server data

You need a **legally obtained World of Warcraft 3.3.5a client, build 12340** (`Wow.exe` → Properties → Details →
version 3.3.5.12340). This project does not distribute, link to or bake into any image the game client or data
extracted from it. Extracted data is derived from proprietary Blizzard files: keep it on your own server and do not
redistribute it.

## 1. Server data (once per server)

The worldserver needs data extracted from the client: `dbc/`, `maps/`, `vmaps/`, `mmaps/` and optionally `Cameras/`.
The `wow-tools` image contains AzerothCore's extractors (`map_extractor`, `vmap4_extractor`, `vmap4_assembler`,
`mmaps_generator`) built from the same revision as the server, so the data format always matches.

Expected duration: dbc + maps ≈ 10 min, vmaps ≈ 20–40 min, **mmaps 1–6 h** depending on CPU. The result is a few GB.

### Option A — extract on the VPS (limited to 2 CPUs / 4 GB by default)

```bash
# copy your client to the VPS (only needed during extraction)
rsync -a --info=progress2 "/path/to/WoW 3.3.5a/" user@vps:/srv/wow/client/

# on the VPS, in tmux/screen because mmaps take hours
wowctl extract-data --client /srv/wow/client --output /srv/wow/client-data --tag sha-<12 hex> --threads 2
sudo chmod -R a+rX /srv/wow/client-data
rm -rf /srv/wow/client          # optional: the client is no longer needed on the server
```

`--tag` is the image tag you deploy (`WOW_IMAGE_TAG`). The container runs with `--network none`, mounts the client
read-only and writes only to the output directory, as your own user. Raise `--threads` only if the other
applications on the VPS can spare the CPU.

### Option B — extract on your PC, upload the result

With Docker on your PC (much faster on a desktop CPU):

```bash
mkdir -p client-data
docker run --rm --network none --user "$(id -u):$(id -g)" \
  -v "/path/to/WoW 3.3.5a:/client:ro" -v "$PWD/client-data:/output" \
  ghcr.io/mskalda/wow-tools:sha-<12 hex> \
  extract-client-data --client /client --output /output --threads 8
rsync -a --info=progress2 client-data/ user@vps:/srv/wow/client-data/
ssh user@vps 'sudo chmod -R a+rX /srv/wow/client-data'
```

On Windows (PowerShell, Docker Desktop) drop the `--user` option and use e.g.
`-v "C:\Games\WoW335:/client:ro" -v "C:\wow\client-data:/output"`.
If the image is private, `docker login ghcr.io` first.

### Check

The result must look like this (the `data-check` service enforces minimum counts on every deployment):

```
/srv/wow/client-data/
  dbc/      ≥ 200 *.dbc     (3.3.5a has ~246)
  maps/     ≥ 1000 *.map
  vmaps/    *.vmtree, *.vmtile
  mmaps/    *.mmap, *.mmtile
  Cameras/  optional
```

```bash
wowctl logs data-check --tail 20
```

`client data check passed` → Deploy again (or it already passed during this deployment) and the worldserver starts.

## 2. Game client configuration (each player)

1. Open `Data/<locale>/realmlist.wtf` in the client folder (e.g. `Data/enUS/realmlist.wtf` or `Data/enGB/…`) and
   replace its content with one line:

   ```
   set realmlist 127.0.0.1
   ```

   Use `127.0.0.1` with the SSH tunnel, or the VPS's VPN address / public host name — the same value the admin set
   as `REALM_ADDRESS` (see [COOLIFY_DEPLOYMENT.md](COOLIFY_DEPLOYMENT.md#network-access)).
2. If `WTF/Config.wtf` contains a `SET realmlist` line, change it the same way (or delete that line).
3. Start `Wow.exe` directly (not the launcher, which may try to download patches).
4. Log in with the account name and password the admin created for you. Account names are case-insensitive;
   passwords are limited to 16 characters by the 3.3.5a client.

SSH tunnel for players with SSH access to the VPS (keep it open while playing):

```bash
ssh -N -L 3724:127.0.0.1:3724 -L 8085:127.0.0.1:8085 user@your-vps
```

## 3. Accounts (admin, on the VPS)

There is no public registration. Passwords are always prompted (or read from stdin), never passed as arguments, so
they do not end up in shell history, process lists or logs.

```bash
wowctl account create alice                 # prompts for the password twice
wowctl account create gmbob --gm 2          # with GM level (0 player, 1 moderator, 2 GM, 3 admin)
wowctl account password alice               # reset a password
wowctl account gm alice 0                   # change GM level (live console if the worldserver runs)
wowctl account list                         # real accounts (--all includes bot accounts)
wowctl account info alice                   # details + characters with their GUIDs
printf '%s\n' "$NEWPW" | wowctl account create carol   # non-interactive (from a secret store)
```

Players can change their own password in game: `.account password <old> <new> <new>`.

Recommendations: give GM rights only to separate admin accounts, not to accounts used for normal play, and keep
`REALM_ALLOWED_SECURITY_LEVEL=0` except during maintenance (`1`+ = only GMs may log in).
