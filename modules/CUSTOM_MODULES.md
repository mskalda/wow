# Custom modules (mskalda/wow)

Custom features (quests, NPCs, items, encounters, scaling, events, Lua via a compatible module, …) belong in
**AzerothCore modules** under `modules/`, not in the core sources. That keeps upstream merges conflict-free
([docs/UPSTREAM_UPDATES.md](../docs/UPSTREAM_UPDATES.md)). General module documentation:
[how_to_make_a_module.md](how_to_make_a_module.md).

## Adding a module

1. Add it as a pinned submodule (third-party) or as a normal directory in a separate repository you own:

   ```bash
   git submodule add https://github.com/<owner>/<module>.git modules/<module>
   git -C modules/<module> checkout <reviewed-commit-sha>
   git add .gitmodules modules/<module>
   ```

   (`/modules/*` is gitignored upstream; `git submodule add` and `git add -f` still work.)
2. Check compatibility with the **Playerbot** core branch (mod-playerbots changes some core hooks) and that it does not
   conflict with mod-playerbots or mod-ah-bot-plus.
3. Configuration: the build installs `modules/<module>/conf/*.conf.dist`; the entrypoint renders it at every start.
   Set its keys through `AC_*` environment variables added to the worldserver service in
   `deploy/docker-compose.yml` (name via `python3 deploy/tools/conf-key-to-env.py <Key>`);
   `deploy/tests/check_conf_keys.py` verifies every such name against the module's `.conf.dist`.
4. SQL: `dbimport` applies a module's SQL directories whose names contain `world`, `characters` or `auth`
   (AzerothCore convention: `data/sql/db-world`, `db-characters`, `db-auth`) during the `db-import` step of every
   deployment and records them as `MODULE` updates. Never edit applied SQL files; add new ones.
5. Open a pull request: CI builds the images with the module and runs the stack test. Deploy the new `sha-…` tag.

Custom C++ for this server can also live in a module of its own in this repository (e.g. `modules/mod-wow-custom/`,
add `!/modules/mod-wow-custom/` to `.gitignore`).

## Out of scope for now

Administration dashboard, armory and statistics are meant to read the databases **read-only** through a separate
MySQL user (create it with explicit `SELECT` grants) or through the population query in
`deploy/docker/ops/bin/wow-population` — never through SOAP/RA, which stay disabled.
