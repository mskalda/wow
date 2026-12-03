#!/usr/bin/env python3
"""Fail if the deployment sets an AC_* variable that maps to no real config key.

AzerothCore reads AC_<UPPER_SNAKE(key)> for every config key it looks up, so a typo in a
variable name silently does nothing. This check collects every key from the shipped
*.conf.dist files (core apps, dbimport, modules), converts them with the same algorithm
as the core (deploy/tools/conf-key-to-env.py) and compares them with every AC_* name used
in deploy/docker-compose.yml and deploy/docker/Dockerfile.

usage: check_conf_keys.py [REPO_ROOT]
"""
import importlib.util
import pathlib
import re
import sys

ROOT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()

# AC_* variables read with getenv() by the core itself (not config keys).
NON_KEY_VARS = {
    "AC_DISABLE_INTERACTIVE",   # src/server/database/Updater/DBUpdater.cpp
    "AC_CONFIG_POLICY",         # src/common/Configuration/Config.cpp
}

spec = importlib.util.spec_from_file_location("k2e", ROOT / "deploy/tools/conf-key-to-env.py")
k2e = importlib.util.module_from_spec(spec)
spec.loader.exec_module(k2e)

key_re = re.compile(r"^\s*([A-Za-z][A-Za-z0-9_.\-]*)\s*=")
dist_files = (
    list((ROOT / "src/server/apps").rglob("*.conf.dist"))
    + list((ROOT / "src/tools").rglob("*.conf.dist"))
    + list((ROOT / "modules").glob("*/conf/*.conf.dist"))
)
known = {}
for f in dist_files:
    for line in f.read_text(encoding="utf-8", errors="replace").splitlines():
        m = key_re.match(line)
        if m:
            known.setdefault(k2e.ini_key_to_env(m.group(1)), (m.group(1), f.relative_to(ROOT)))

used = {}
for f in (ROOT / "deploy/docker-compose.yml", ROOT / "deploy/docker/Dockerfile"):
    for n, line in enumerate(f.read_text(encoding="utf-8").splitlines(), 1):
        if line.lstrip().startswith("#"):
            continue
        for var in re.findall(r"\b(AC_[A-Z0-9_]+)\b", line):
            used.setdefault(var, f"{f.relative_to(ROOT)}:{n}")

unknown = sorted(v for v in used if v not in known and v not in NON_KEY_VARS)
print(f"{len(dist_files)} .conf.dist files, {len(known)} keys; {len(used)} AC_* variables used")
for v in sorted(used):
    if v in known:
        print(f"  ok      {v:<70} {known[v][0]}")
for v in unknown:
    print(f"  UNKNOWN {v:<70} ({used[v]})")
sys.exit(1 if unknown else 0)
