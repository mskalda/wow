# shellcheck shell=bash
# Shared helpers for the wow-ops image. Sourced by /opt/wow/bin/* scripts.
#
# Connection settings come from the environment (see deploy/.env.example):
#   DB_HOST, DB_PORT, DB_ROOT_PASSWORD (bootstrap only), DB_APP_USER, DB_APP_PASSWORD,
#   DB_AUTH_NAME, DB_WORLD_NAME, DB_CHARACTERS_NAME, DB_PLAYERBOTS_NAME
# Passwords are written to private option files (mode 600) and never passed on argv.

set -euo pipefail
umask 077

DB_HOST="${DB_HOST:-database}"
DB_PORT="${DB_PORT:-3306}"
DB_APP_USER="${DB_APP_USER:-acore}"
DB_AUTH_NAME="${DB_AUTH_NAME:-acore_auth}"
DB_WORLD_NAME="${DB_WORLD_NAME:-acore_world}"
DB_CHARACTERS_NAME="${DB_CHARACTERS_NAME:-acore_characters}"
DB_PLAYERBOTS_NAME="${DB_PLAYERBOTS_NAME:-acore_playerbots}"
BACKUP_ROOT="${BACKUP_ROOT:-/backups}"
WOW_TMP="${WOW_TMP:-/tmp/wow}"
# VERIFY_DB_PREFIX is used by wow-backup-verify, which sources this file.
# shellcheck disable=SC2034
VERIFY_DB_PREFIX="wowverify_"

mkdir -p "$WOW_TMP"
chmod 700 "$WOW_TMP"

log()  { printf '%s [%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${WOW_SCRIPT:-wow}" "$*"; }
warn() { log "WARNING: $*" >&2; }
die()  { log "ERROR: $*" >&2; exit 1; }

all_databases() {
  printf '%s\n' "$DB_AUTH_NAME" "$DB_CHARACTERS_NAME" "$DB_WORLD_NAME" "$DB_PLAYERBOTS_NAME"
}

# Validate identifiers we interpolate into SQL (database names, account names).
is_identifier() { [[ "$1" =~ ^[A-Za-z0-9_]{1,64}$ ]]; }

for _db in $(all_databases); do
  is_identifier "$_db" || die "invalid database name in environment: ${_db}"
done
unset _db
is_identifier "$DB_APP_USER" || die "invalid DB_APP_USER"

# write_option_file ROLE USER PASSWORD -> prints path of a [client] option file
write_option_file() {
  local role="$1" user="$2" password="$3" file="${WOW_TMP}/my-${1}.cnf" escaped
  [[ -n "$password" ]] || die "password for ${role} connection is empty"
  escaped="${password//\\/\\\\}"
  escaped="${escaped//\"/\\\"}"
  {
    printf '[client]\n'
    printf 'host=%s\nport=%s\nuser=%s\n' "$DB_HOST" "$DB_PORT" "$user"
    printf 'password="%s"\n' "$escaped"
    printf 'default-character-set=utf8mb4\n'
  } > "$file"
  chmod 600 "$file"
  printf '%s' "$file"
}

app_cnf()  { write_option_file app "$DB_APP_USER" "${DB_APP_PASSWORD:-}"; }
root_cnf() { write_option_file root root "${DB_ROOT_PASSWORD:-}"; }

# sql_app [mysql args...]  /  sql_root [mysql args...]  (batch mode, no column names)
sql_app()  { mysql --defaults-extra-file="$(app_cnf)" --batch --skip-column-names "$@"; }
sql_root() { mysql --defaults-extra-file="$(root_cnf)" --batch --skip-column-names "$@"; }

# wait_for_db CNF_FUNC [timeout_seconds]
wait_for_db() {
  local fn="$1" timeout="${2:-300}" start now
  start="$(date +%s)"
  until mysqladmin --defaults-extra-file="$($fn)" ping --silent >/dev/null 2>&1; do
    now="$(date +%s)"
    (( now - start < timeout )) || die "database ${DB_HOST}:${DB_PORT} not reachable after ${timeout}s"
    sleep 3
  done
}

# db_table_count DB -> number of tables (0 when the database does not exist)
db_table_count() {
  sql_app -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$1';"
}

# sql_quote STRING -> single-quoted SQL string literal (for trusted-charset values only)
sql_quote() { local s="${1//\\/\\\\}"; s="${s//\'/\\\'}"; printf "'%s'" "$s"; }

human_size() { du -sh "$1" 2>/dev/null | cut -f1; }
