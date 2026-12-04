# Upstream updates, releases and rollback

## Branches and remotes

| | |
|---|---|
| `origin` | `https://github.com/mskalda/wow` — branch **`main`** is what gets deployed (default branch) |
| `origin/Playerbot` | untouched copy of the fork's original branch |
| `upstream` | `https://github.com/mod-playerbots/azerothcore-wotlk` (branch `Playerbot`), push disabled |
| `modules/mod-playerbots` | submodule → `https://github.com/mod-playerbots/mod-playerbots` |
| `modules/mod-ah-bot-plus` | submodule → `https://github.com/NathanHandley/mod-ah-bot-plus` |

`main` = upstream `Playerbot` + additions in new paths only (`deploy/`, `docs/`, `README.md`,
`.github/workflows/wow-images.yml`, `.gitmodules`, `modules/CUSTOM_MODULES.md`, the two submodules) + a two-line
pointer at the top of `.github/README.md`. No upstream C++ or SQL file is modified, so upstream merges are normally
conflict-free.

Setting up a fresh clone:

```bash
git clone --recurse-submodules https://github.com/mskalda/wow.git && cd wow
git remote add upstream https://github.com/mod-playerbots/azerothcore-wotlk.git
git remote set-url --push upstream DISABLE_PUSH_TO_UPSTREAM
```

## Updating core and modules

mod-playerbots depends on hooks in the `Playerbot` core branch; **update both together** to revisions from about the
same date (check mod-playerbots' recent commits/issues for "requires core update" notes).

```bash
git switch main && git pull --ff-only
git switch -c update/$(date +%Y%m%d)

git fetch upstream Playerbot
git log --oneline main..upstream/Playerbot | head -50      # what is coming
git merge --no-ff upstream/Playerbot                       # normally conflict-free

git -C modules/mod-playerbots fetch origin
git -C modules/mod-playerbots log --oneline HEAD..origin/master | head -50
git -C modules/mod-playerbots checkout <commit-sha>        # a specific, reviewed commit
git -C modules/mod-ah-bot-plus fetch origin
git -C modules/mod-ah-bot-plus checkout <commit-sha>
git add modules/mod-playerbots modules/mod-ah-bot-plus
git commit -m "Bump core, mod-playerbots and mod-ah-bot-plus"

python3 deploy/tests/check_conf_keys.py .                  # config keys still exist?
git push -u origin HEAD                                     # then open a pull request to main
```

The pull request runs the full CI (build + stack test) **without** publishing images. Read the diff of
`*.conf.dist` files (`git diff main -- '*.conf.dist'`) for renamed/removed keys and new defaults; `check_conf_keys.py`
fails if a key used by `deploy/` disappeared.

### Merge conflicts

- `.github/README.md`: take upstream's version and re-add the two pointer lines at the top.
- `.gitmodules` (only if upstream ever adds submodules): keep both sets of entries.
- Anything else in `deploy/`, `docs/`, `README.md`, `wow-images.yml` is ours — upstream does not have these paths.
  If upstream ever adds a file with the same path, rename ours rather than merge contents.

Never force-push `main`; merge the PR normally.

## Releasing to the server

1. Merge the PR into `main`. CI builds, runs the stack test and pushes images tagged `sha-<12 hex>` (and moves `main`).
   For a named release also push a tag: `git tag -a v1.1.0 -m "…" && git push origin v1.1.0` (images `v1.1.0`).
2. Optional: copy the newest backup to a scratch machine and try the new images there first.
3. Coolify: set `WOW_IMAGE_TAG` to the new tag → **Deploy**. `db-init` takes a `pre-upgrade-<old>-to-<new>` backup
   automatically, `db-import` applies migrations, `realm-config` and `data-check` run, servers restart.
4. Check: `wowctl status`, `wowctl info`, `wowctl bots`, log in with a client.

New core revisions sometimes change the client data format (rare for 3.3.5a, but it happens for mmaps). If
`data-check` or the worldserver log complains about map/mmap versions, re-extract with the new `wow-tools` tag
([CLIENT_SETUP.md](CLIENT_SETUP.md)).

## Rollback

```bash
# Coolify: WOW_IMAGE_TAG = previous tag  -> Deploy
wowctl backups                                   # find pre-upgrade-<old>-to-<new>
wowctl restore <that backup>                     # only if the new version already migrated the DB
```

Images are never deleted by this project, so every previous `sha-…` tag stays pullable (unless you delete packages
on GitHub yourself).

## GitHub Actions and GHCR costs/limits

- This repository is public, so standard GitHub-hosted runners are free. A cold build takes roughly 1.5–3 h on a
  4-vCPU runner (job limit 6 h, workflow timeout 340 min); ccache (stored in the 10 GB Actions cache of the
  repository) makes later builds much faster.
- Pushes that only touch `docs/**` or `*.md` do not trigger a build.
- Public GHCR packages are free. Private packages count against your account's GitHub Packages storage and
  data-transfer quota (pulls from the VPS) — check GitHub's current billing page before making them private.
- If you ever make the repository private, Actions minutes count against your plan's quota as well; a cold build
  alone uses a large part of a free plan's monthly minutes.

## Private repository

GitHub forks of public repositories are public and cannot be made private. Options if you need privacy:

1. **Keep it public (recommended).** The repository contains no secrets, credentials, database dumps or Blizzard data
   — all of that lives only on the server and in Coolify's environment variables.
2. **Separate private repository (not a fork):** create an empty private repository, then
   `git push --mirror` a bare clone into it (GitHub's "duplicating a repository" procedure). It loses the fork
   relationship (no "sync fork" button; upstream merges work the same with the `upstream` remote). Connect Coolify
   through its GitHub App or a deploy key, keep `wow-images.yml`, and mind the Actions-minutes and Packages quotas.

**Licensing obligations** (summary, not legal advice): AzerothCore and mod-playerbots are GPL-2.0; some files of
mod-ah-bot-plus carry AGPL-3.0 headers (`src/ah_bot_loader.cpp`, `src/AuctionHouseBotScript.cpp`).

- GPL-2.0: if you distribute binaries (e.g. public container images), the corresponding source must be available —
  this public repository at the image's revision (`org.opencontainers.image.revision` label) provides it.
- AGPL-3.0 §13: if you run a **modified** version of AGPL-covered code that users interact with over a network, you
  must offer those users its source. Keeping the exact source public (as here) satisfies this; with a private
  repository you would have to provide the source to your players another way.
- Keep the upstream `LICENSE`, copyright notices and `AUTHORS` files intact.
