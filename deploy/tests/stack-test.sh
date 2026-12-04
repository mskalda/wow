#!/usr/bin/env bash
# stack-test.sh - integration test of deploy/docker-compose.yml with real images, but
# WITHOUT proprietary client data (so the worldserver itself cannot be started here).
#
# Covers: compose validation, DB bootstrap + least privilege, core and module migrations,
# realm configuration, authserver + real SRP6 login (deploy/tests/auth_probe.py), wowctl
# account management, backups (verify, restore test, retention, restore, pre-upgrade),
# idempotent redeploy, resource limits, port binding, network isolation, container
# hardening, config overrides, brute-force ban and a secret scan of all logs.
#
# usage: WOW_IMAGE_TAG=<tag> [WOW_IMAGE_REGISTRY=ghcr.io/mskalda] deploy/tests/stack-test.sh
# Requires: docker with compose v2, python3. Creates and removes compose project "wowci".
set -uo pipefail

DEPLOY="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DEPLOY" || exit 1
: "${WOW_IMAGE_TAG:?set WOW_IMAGE_TAG}"
REG="${WOW_IMAGE_REGISTRY:-ghcr.io/mskalda}"
P="${WOWCI_PROJECT:-wowci}"
WORK="$(mktemp -d)"
ENVF="${WORK}/ci.env"
WOWCTL=("${DEPLOY}/bin/wowctl" -p "$P")
PROBE=(python3 "${DEPLOY}/tests/auth_probe.py" 127.0.0.1 3724)
RESULTS=()
FAILED=0

gen() { python3 -c 'import secrets,string,sys; a=string.ascii_letters+string.digits; print("".join(secrets.choice(a) for _ in range(int(sys.argv[1]))))' "$1"; }
DB_ROOT_PASSWORD="$(gen 32)"
DB_APP_PASSWORD="$(gen 32)"
PLAYER_PW="Pl$(gen 10)"
PLAYER_PW2="Np$(gen 10)"
GM_PW="Gm$(gen 12)"
SECOND_PW="Sc$(gen 10)"
mkdir -p "${WORK}/backups" "${WORK}/client-data"

cat > "$ENVF" <<EOF
WOW_IMAGE_TAG=${WOW_IMAGE_TAG}
WOW_IMAGE_REGISTRY=${REG}
DB_ROOT_PASSWORD=${DB_ROOT_PASSWORD}
DB_APP_PASSWORD=${DB_APP_PASSWORD}
BACKUP_PATH=${WORK}/backups
CLIENT_DATA_PATH=${WORK}/client-data
BACKUP_MIN_FREE_MB=512
AUTHSERVER_CONF_OVERRIDES="StrictVersionCheck = 0\nWrongPass.Logging = 0"
EOF

# --- helpers ------------------------------------------------------------------------------
dc() { docker compose -p "$P" --env-file "$ENVF" -f docker-compose.yml "$@"; }
cid() { dc ps -a -q "$1" | head -n1; }
all_ids() { dc ps -a -q; }
sqlq() { dc exec -T backup bash -c 'source /opt/wow/lib/common.sh && sql_app -e "$1"' _ "$1"; }
backups_ls() { dc exec -T backup sh -c 'ls -1 /backups' | tr -d '\r'; }
exit_code() { docker inspect -f '{{.State.ExitCode}}' "$(cid "$1")" 2>/dev/null; }
with_pw() { local pw="$1"; shift; printf '%s\n' "$pw" | "$@"; }          # with_pw PW cmd...
wowctl() { "${WOWCTL[@]}" "$@"; }
probe() { local pw="$1"; shift; printf '%s\n' "$pw" | "${PROBE[@]}" "$@"; }
log() { printf '\n=== %s\n' "$*"; }

record() { # record STATUS NAME [detail]
  RESULTS+=("$1|$2|${3:-}")
  if [[ "$1" == "FAIL" ]]; then FAILED=$((FAILED + 1)); printf '  FAIL  %s  %s\n' "$2" "${3:-}"
  else printf '  PASS  %s\n' "$2"; fi
}
check() { # check NAME cmd...   -> PASS if cmd exits 0
  local name="$1" out; shift
  if out="$("$@" 2>&1)"; then record PASS "$name"
  else record FAIL "$name" "$(printf '%s' "$out" | tail -n 6 | tr '\n' ' ' | cut -c1-400)"; fi
}
check_not() { # check_not NAME cmd...   -> PASS if cmd exits non-zero
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then record FAIL "$name" "command unexpectedly succeeded"; else record PASS "$name"; fi
}
equals()   { [[ "$1" == "$2" ]] || { echo "expected '$2', got '$1'"; return 1; }; }
contains() { [[ "$1" == *"$2"* ]] || { echo "'$2' not found in: ${1:0:300}"; return 1; }; }
matches()  { grep -Eq -- "$2" <<< "$1" || { echo "pattern '$2' not found in: ${1:0:300}"; return 1; }; }
gt()       { [[ "$1" =~ ^[0-9]+$ ]] && (( $1 > $2 )) || { echo "expected > $2, got '$1'"; return 1; }; }

wait_health() { # wait_health SERVICE TIMEOUT
  local s="" i=0
  while (( i < $2 )); do
    s="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$(cid "$1")" 2>/dev/null)"
    [[ "$s" == "healthy" ]] && return 0
    sleep 5; i=$((i + 5))
  done
  echo "$1 not healthy after $2s (status: ${s:-none})"; return 1
}
listen_ports() { # hex ports in LISTEN state inside a container
  # 0B00007F = 127.0.0.11: Docker's embedded DNS resolver listens there on a random port in
  # every container attached to a user-defined network; it is not opened by the service.
  docker exec "$(cid "$1")" cat /proc/net/tcp /proc/net/tcp6 2>/dev/null \
    | awk '$4 == "0A" { split($2, a, ":"); if (a[1] != "0B00007F") print a[2] }' \
    | sort -u | tr '\n' ' ' | sed 's/ $//'
}
limits() { docker inspect -f '{{.HostConfig.NanoCpus}} {{.HostConfig.Memory}} {{.HostConfig.MemorySwap}}' "$(cid "$1")"; }

cleanup() {
  log "collecting logs and cleaning up"
  if [[ -n "${WOWCI_ARTIFACT_DIR:-}" ]]; then
    mkdir -p "$WOWCI_ARTIFACT_DIR"
    dc logs --no-color --timestamps > "${WOWCI_ARTIFACT_DIR}/compose.log" 2>&1 || true
  fi
  [[ "${WOWCI_KEEP:-0}" == "1" ]] && return 0
  dc down -v --remove-orphans >/dev/null 2>&1 || true
  # backups are root-owned (written by the ops container); remove them the same way
  docker run --rm -v "${WORK}:/w" --entrypoint sh "${REG}/wow-ops:${WOW_IMAGE_TAG}" -c 'rm -rf /w/backups' >/dev/null 2>&1 || true
  rm -rf "$WORK" 2>/dev/null || true
}
trap cleanup EXIT

WS_IMG="${REG}/wow-worldserver:${WOW_IMAGE_TAG}"
TOOLS_IMG="${REG}/wow-tools:${WOW_IMAGE_TAG}"

###############################################################################
log "1. compose validation"
check "compose config is valid" dc config -q
check_not "compose refuses to start without required secrets" \
  env -u DB_ROOT_PASSWORD -u DB_APP_PASSWORD docker compose -p "${P}x" -f docker-compose.yml config -q

log "2. images"
check "worldserver binary runs (--version)" \
  docker run --rm --entrypoint /azerothcore/env/dist/bin/worldserver "$WS_IMG" --version
check "mod-playerbots compiled into worldserver" \
  docker run --rm --entrypoint grep "$WS_IMG" -q "Playerbots.MinRandomBots" /azerothcore/env/dist/bin/worldserver
check "mod-ah-bot-plus compiled into worldserver" \
  docker run --rm --entrypoint grep "$WS_IMG" -q "AuctionHouseBot.GUIDs" /azerothcore/env/dist/bin/worldserver
check "core + module configs rendered at container start" docker run --rm -e ACORE_COMPONENT=inspect "$WS_IMG" \
  bash -c 'test -f etc/worldserver.conf && test -f etc/modules/playerbots.conf && test -f etc/modules/mod_ahbot.conf'
check "playerbots SQL tree shipped in worldserver image" docker run --rm --entrypoint test "$WS_IMG" \
  -f /azerothcore/modules/mod-playerbots/data/sql/playerbots/base/playerbots_random_bots.sql
check "worldserver image contains no client data" \
  equals "$(docker run --rm --entrypoint ls "$WS_IMG" -A /azerothcore/env/dist/data)" ""
check "tools image: extractor help" docker run --rm "$TOOLS_IMG" extract-client-data --help
check_not "tools image: refuses a missing client dir" \
  docker run --rm "$TOOLS_IMG" extract-client-data --client /nope --output /tmp/out
rc=0; docker run --rm --entrypoint wow-console "$WS_IMG" account create foo bar >/dev/null 2>&1 || rc=$?
check "wow-console refuses commands carrying passwords" equals "$rc" "3"

log "3. deploy (database, db-init, db-import, realm-config, authserver, backup)"
check "stack starts" dc up -d authserver backup
check "authserver healthy" wait_health authserver 1200
check "backup service healthy" wait_health backup 300
for s in db-init db-import realm-config; do
  check "one-shot ${s} exited 0" equals "$(exit_code "$s")" "0"
done
dc_out="$(dc run --rm data-check 2>&1)"; rc=$?
check "data-check fails without client data" gt "$rc" 0
check "data-check explains what is missing" contains "$dc_out" "client data incomplete"

log "4. databases and migrations"
check "acore_auth populated" gt "$(sqlq "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='acore_auth';")" 10
check "acore_world populated" gt "$(sqlq "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='acore_world';")" 100
check "acore_characters populated" gt "$(sqlq "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='acore_characters';")" 50
check "acore_playerbots created (filled by the worldserver on first start)" \
  equals "$(sqlq "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='acore_playerbots';")" "1"
check "mod-playerbots world SQL applied by db-import" \
  gt "$(sqlq "SELECT COUNT(*) FROM acore_world.updates WHERE state='MODULE' AND name LIKE '%playerbots%';")" 0
check "mod-playerbots characters SQL applied by db-import" \
  gt "$(sqlq "SELECT COUNT(*) FROM acore_characters.updates WHERE state='MODULE' AND name LIKE '%playerbots%';")" 0
check "realmlist row (name|address|port|type|build)" \
  equals "$(sqlq "SELECT CONCAT_WS('|',name,address,port,icon,gamebuild) FROM acore_auth.realmlist WHERE id=1;")" \
  "Azeroth|127.0.0.1|8085|1|12340"
check "MOTD discloses Playerbots" contains "$(sqlq "SELECT text FROM acore_auth.motd WHERE realmid=1;")" "Playerbots"
check_not "app user cannot read mysql.user" sqlq "SELECT COUNT(*) FROM mysql.user;"
check_not "app user cannot create other databases" sqlq "CREATE DATABASE wowci_evil;"

log "5. accounts and real SRP6 login against the authserver"
check "wowctl account create (player)" with_pw "$PLAYER_PW" wowctl account create citest1
check_not "duplicate account rejected" with_pw "$PLAYER_PW" wowctl account create citest1
check_not "Playerbots account prefix is reserved" with_pw "$PLAYER_PW" wowctl account create rndbot999
check "login with correct password + realm list" probe "$PLAYER_PW" citest1 --expect-realm Azeroth
check "login with wrong password rejected" probe "wrongpass" citest1 --expect-fail
check "wowctl account password" with_pw "$PLAYER_PW2" wowctl account password citest1
check "old password no longer works" probe "$PLAYER_PW" citest1 --expect-fail
check "new password works" probe "$PLAYER_PW2" citest1 --expect-realm Azeroth
check "wowctl account create --gm 3" with_pw "$GM_PW" wowctl account create citestgm --gm 3
check "GM account can log in" probe "$GM_PW" citestgm --expect-realm Azeroth
check "wowctl account gm (offline SQL fallback)" wowctl account gm citest1 2
list="$(wowctl account list 2>&1)"
check "account list shows GM level 3" matches "$list" 'CITESTGM +3 '
check "account list shows GM level 2" matches "$list" 'CITEST1 +2 '
check "wowctl account info" contains "$(wowctl account info citest1 2>&1)" "username=CITEST1"
check_not "account info of an unknown account fails" wowctl account info citestnobody
check "wowctl population" contains "$(wowctl population 2>&1)" "online characters : 0"
check "wowctl status" wowctl status

log "6. backups"
check "wowctl backup" wowctl backup --label ci
FIRST_BACKUP="$(backups_ls | grep '_ci$' | tail -n1)"
check "backup directory created" test -n "$FIRST_BACKUP"
check "backup has auth/world/characters dumps, checksums, manifest" dc exec -T backup sh -c \
  "cd '/backups/${FIRST_BACKUP}' && test -s acore_auth.sql.gz && test -s acore_world.sql.gz && test -s acore_characters.sql.gz && test -s SHA256SUMS && grep -q verified=1 MANIFEST"
check "wowctl verify-backup --restore-test" wowctl verify-backup "$FIRST_BACKUP" --restore-test
check "scratch verify databases dropped afterwards" \
  equals "$(sqlq "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name LIKE 'wowverify%';")" "0"
dc exec -T backup sh -c "cp -r '/backups/${FIRST_BACKUP}' /backups/19990101T000000Z_corrupt && printf x >> /backups/19990101T000000Z_corrupt/acore_auth.sql.gz" >/dev/null 2>&1
check_not "corrupted backup is detected" dc exec -T backup wow-backup-verify 19990101T000000Z_corrupt
dc exec -T backup rm -rf /backups/19990101T000000Z_corrupt >/dev/null 2>&1
for i in 1 2 3; do
  dc exec -T -e BACKUP_RETENTION_DAILY=2 backup wow-backup --label daily >/dev/null 2>&1
  sleep 1
done
check "retention keeps BACKUP_RETENTION_DAILY daily backups" equals "$(backups_ls | grep -c '_daily$')" "2"
check "daily retention leaves other backups alone" contains "$(backups_ls)" "$FIRST_BACKUP"

log "7. restore (explicit, with safety backup)"
check "create an account after the backup" with_pw "$SECOND_PW" wowctl account create citest2
check "restore without --confirm-overwrite is a dry run" dc exec -T backup wow-restore "$FIRST_BACKUP" --db acore_auth
check "dry run changed nothing" probe "$SECOND_PW" citest2 --expect-realm Azeroth
docker stop -t 30 "$(cid authserver)" >/dev/null 2>&1
check "authserver graceful stop (exit 0)" equals "$(exit_code authserver)" "0"
check "restore acore_auth" dc exec -T backup wow-restore "$FIRST_BACKUP" --confirm-overwrite --db acore_auth
check "pre-restore safety backup exists" matches "$(backups_ls)" '_pre-restore$'
docker start "$(cid authserver)" >/dev/null 2>&1
check "authserver healthy after restore" wait_health authserver 300
check "account created after the backup is gone" probe "$SECOND_PW" citest2 --expect-fail
check "account from the backup logs in" probe "$PLAYER_PW2" citest1 --expect-realm Azeroth

log "8. redeploy is idempotent; a new revision triggers a pre-upgrade backup"
check "redeploy (compose up again)" dc up -d authserver backup
check "authserver healthy after redeploy" wait_health authserver 600
for s in db-init db-import realm-config; do
  check "one-shot ${s} re-ran with exit 0" equals "$(exit_code "$s")" "0"
done
check_not "no pre-upgrade backup for an unchanged revision" matches "$(backups_ls)" 'pre-upgrade'
check "data survives redeploy" probe "$PLAYER_PW2" citest1 --expect-realm Azeroth
dc exec -T backup sh -c 'echo 0000000000000000000000000000000000000000 > /backups/.deployed-revision'
check "db-init after a revision change" dc run --rm db-init
check "pre-upgrade backup created" matches "$(backups_ls)" '_pre-upgrade-000000000000-to-[0-9a-f]{12}$'
check "database container restart" dc restart database
check "database healthy after restart" wait_health database 300
check "authserver container restart" dc restart authserver
check "authserver healthy after restart" wait_health authserver 300
check "data survives container restarts" probe "$PLAYER_PW2" citest1 --expect-realm Azeroth

log "9. limits, ports, isolation, hardening"
check "limits: database 2 CPU / 2 GiB, no swap" equals "$(limits database)" "2000000000 2147483648 2147483648"
check "limits: authserver 0.5 CPU / 256 MiB, no swap" equals "$(limits authserver)" "500000000 268435456 268435456"
check "limits: backup 1 CPU / 512 MiB" equals "$(limits backup)" "1000000000 536870912 536870912"
check "limits: db-import 1 CPU / 1 GiB" equals "$(limits db-import)" "1000000000 1073741824 1073741824"
check "limits: db-init 1 CPU / 512 MiB" equals "$(limits db-init)" "1000000000 536870912 536870912"
check "limits: realm-config 0.25 CPU / 128 MiB" equals "$(limits realm-config)" "250000000 134217728 134217728"
check "cgroup enforces the authserver memory limit" \
  equals "$(docker exec "$(cid authserver)" cat /sys/fs/cgroup/memory.max)" "268435456"
check "cgroup enforces the authserver CPU limit" \
  equals "$(docker exec "$(cid authserver)" cat /sys/fs/cgroup/cpu.max)" "50000 100000"
check "authserver published on 127.0.0.1 only" equals "$(dc port authserver 3724)" "127.0.0.1:3724"
check "database has no published ports" \
  equals "$(docker inspect -f '{{range $p, $b := .NetworkSettings.Ports}}{{if $b}}{{$p}} {{end}}{{end}}' "$(cid database)")" ""
check_not "backend network has no internet access" dc exec -T backup python3 -c \
  'import socket; socket.create_connection(("1.1.1.1", 443), timeout=5)'
check "authserver listens on 3724 only (no SOAP/RA)" equals "$(listen_ports authserver)" "0E8C"
# shellcheck disable=SC2046
check "no privileged containers" equals "$(docker inspect -f '{{.HostConfig.Privileged}}' $(all_ids) | sort -u)" "false"
# shellcheck disable=SC2046
check_not "no docker socket mounted anywhere" matches "$(docker inspect -f '{{range .Mounts}}{{.Source}} {{end}}' $(all_ids))" 'docker\.sock'
# shellcheck disable=SC2046
check "no-new-privileges on every container" \
  equals "$(docker inspect -f '{{.HostConfig.SecurityOpt}}' $(all_ids) | sort -u)" "[no-new-privileges:true]"
check "authserver runs as uid 1000" equals "$(docker exec "$(cid authserver)" id -u)" "1000"
check "authserver drops all capabilities" contains "$(docker inspect -f '{{.HostConfig.CapDrop}}' "$(cid authserver)")" "ALL"
check "AUTHSERVER_CONF_OVERRIDES applied (logged by key name only)" \
  contains "$(docker logs "$(cid authserver)" 2>&1)" "override applied: StrictVersionCheck"

log "10. brute-force protection (AC_WRONG_PASS_* environment overrides)"
for i in 1 2 3 4 5; do probe "wrong${i}" citest1 --expect-fail >/dev/null 2>&1; done
check "IP banned after 5 wrong passwords" contains "$(probe "$PLAYER_PW2" citest1 --expect-fail 2>&1)" "challenge (code 0x03)"

log "11. secret scan"
{
  dc logs --no-color 2>&1
  for s in db-init db-import realm-config; do docker logs "$(cid "$s")" 2>&1; done
} > "${WORK}/all.log"
check "logs captured" test -s "${WORK}/all.log"
for v in DB_ROOT_PASSWORD DB_APP_PASSWORD PLAYER_PW PLAYER_PW2 GM_PW SECOND_PW; do
  check_not "no ${v} in any container log" grep -qF -- "${!v}" "${WORK}/all.log"
done
manifests="$(dc exec -T backup sh -c 'cat /backups/*/MANIFEST' 2>&1)"
check_not "no DB password in backup manifests" grep -qF -e "$DB_APP_PASSWORD" -e "$DB_ROOT_PASSWORD" <<< "$manifests"

log "12. graceful shutdown"
check "compose stop" dc stop
check "database stopped cleanly (exit 0)" equals "$(exit_code database)" "0"
check "backup scheduler stopped cleanly (exit 0)" equals "$(exit_code backup)" "0"

###############################################################################
pass=0; fail=0
{
  echo "## Stack test (${WOW_IMAGE_TAG})"
  echo
  echo "| Result | Check | Detail |"
  echo "|---|---|---|"
  for r in "${RESULTS[@]}"; do
    IFS='|' read -r st name detail <<< "$r"
    if [[ "$st" == PASS ]]; then pass=$((pass + 1)); icon="PASS"; else fail=$((fail + 1)); icon="**FAIL**"; fi
    printf '| %s | %s | %s |\n' "$icon" "$name" "${detail//|/\\|}"
  done
  echo
  echo "**${pass} passed, ${fail} failed.** Not covered here (no client data in CI): worldserver"
  echo "runtime, Playerbots, AH bot, console FIFO, game-client login."
} > "${WORK}/summary.md"
cat "${WORK}/summary.md"
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then cat "${WORK}/summary.md" >> "$GITHUB_STEP_SUMMARY"; fi
if [[ -n "${WOWCI_ARTIFACT_DIR:-}" ]]; then mkdir -p "$WOWCI_ARTIFACT_DIR"; cp "${WORK}/summary.md" "$WOWCI_ARTIFACT_DIR/"; fi
(( FAILED == 0 ))
