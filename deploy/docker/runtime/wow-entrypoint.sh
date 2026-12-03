#!/usr/bin/env bash
# wow-entrypoint - start an AzerothCore component inside the mskalda/wow images.
#
# On every start:
#   1. Render configuration from the image's reference *.conf.dist files into env/dist/etc
#      (nothing is persisted, so configs can never go stale after an image upgrade).
#   2. Apply optional multi-line "Key = Value" overrides from *_CONF_OVERRIDES variables.
#      AC_* environment variables still take precedence over anything in the files.
#   3. worldserver only: verify client data and attach the console to a FIFO so that
#      `wow-console "<command>"` can be used through `docker exec` (no network endpoint).
#
# Secret values are never printed: overrides are logged by key name only.
set -euo pipefail

AC_ROOT=/azerothcore/env/dist
REF_DIR=/azerothcore/env/ref/etc
CONF_DIR="${AC_ROOT}/etc"
DATA_DIR="${AC_DATA_DIR:-${AC_ROOT}/data}"
CONSOLE_FIFO="${WOW_CONSOLE_FIFO:-${AC_ROOT}/temp/console.fifo}"

log() { printf '[wow-entrypoint] %s\n' "$*"; }
die() { printf '[wow-entrypoint] ERROR: %s\n' "$*" >&2; exit 1; }

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# --check-binaries NAME... : fail if a binary is missing or has unresolved shared libraries.
check_binaries() {
  local name path missing
  for name in "$@"; do
    path="${AC_ROOT}/bin/${name}"
    [[ -x "$path" ]] || die "binary not found or not executable: ${path}"
    missing="$(ldd "$path" 2>&1 | grep 'not found' || true)"
    [[ -z "$missing" ]] || die "unresolved libraries for ${name}: ${missing}"
    log "binary ok: ${name}"
  done
}

# set_conf_key FILE KEY VALUE : replace the first active "KEY = ..." line, or append it.
set_conf_key() {
  local file="$1" key="$2" value="$3" tmp
  tmp="$(mktemp "${file}.XXXXXX")"
  WOW_K="$key" WOW_V="$value" awk '
    BEGIN { k = ENVIRON["WOW_K"]; v = ENVIRON["WOW_V"]; done = 0 }
    {
      line = $0; s = line; sub(/^[ \t]+/, "", s)
      if (!done && substr(s, 1, 1) != "#") {
        eq = index(s, "=")
        if (eq > 0) {
          kk = substr(s, 1, eq - 1); sub(/[ \t]+$/, "", kk)
          if (kk == k) { print k " = " v; done = 1; next }
        }
      }
      print line
    }
    END { if (!done) print k " = " v }
  ' "$file" > "$tmp"
  mv -f "$tmp" "$file"
}

# apply_overrides FILE VARNAME : apply "Key = Value" lines held in the variable VARNAME.
apply_overrides() {
  local file="$1" var="$2" text line key value count=0
  text="${!var:-}"
  [[ -n "$text" ]] || return 0
  [[ -f "$file" ]] || die "${var} is set but ${file} does not exist"
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="$(trim "${line%$'\r'}")"
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" != *=* ]]; then
      log "WARNING: ${var}: ignoring line without '=' (line content not shown)"
      continue
    fi
    key="$(trim "${line%%=*}")"
    value="$(trim "${line#*=}")"
    if [[ ! "$key" =~ ^[A-Za-z0-9_.-]+$ ]]; then
      log "WARNING: ${var}: ignoring invalid key name"
      continue
    fi
    set_conf_key "$file" "$key" "$value"
    log "override applied: ${key} (${file##*/})"
    count=$((count + 1))
  done <<< "$text"
  log "${var}: ${count} override(s) applied"
}

render_config() {
  [[ -d "$REF_DIR" ]] || die "reference config dir ${REF_DIR} missing from image"
  mkdir -p "$CONF_DIR"
  cp -rf "${REF_DIR}/." "${CONF_DIR}/"
  local dist
  while IFS= read -r -d '' dist; do
    cp -f "$dist" "${dist%.dist}"
  done < <(find "$CONF_DIR" -type f -name '*.conf.dist' -print0)
  log "configuration rendered from image (${WOW_VERSION:-dev}, revision ${WOW_REVISION:-unknown})"
}

require_env() {
  local v
  for v in "$@"; do
    [[ -n "${!v:-}" ]] || die "required environment variable ${v} is not set"
  done
}

check_client_data() {
  local d missing=()
  for d in dbc maps vmaps mmaps; do
    if [[ ! -d "${DATA_DIR}/${d}" ]] || [[ -z "$(find "${DATA_DIR}/${d}" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
      missing+=("$d")
    fi
  done
  if (( ${#missing[@]} > 0 )); then
    die "client data incomplete in ${DATA_DIR}: missing/empty: ${missing[*]}. See docs/CLIENT_SETUP.md"
  fi
  log "client data present (dbc, maps, vmaps, mmaps)"
}

# Detailed validation used by the one-shot data-check service (runs as the same uid as the
# worldserver, so it also proves the files are readable by it).
check_client_data_detailed() {
  local errors=0 n f
  log "checking client data in ${DATA_DIR}"
  check_client_data
  for f in dbc/Map.dbc dbc/ChrRaces.dbc dbc/Spell.dbc dbc/AreaTable.dbc; do
    if [[ ! -r "${DATA_DIR}/${f}" ]]; then
      log "MISSING or unreadable: ${f}"; errors=$((errors + 1))
    fi
  done
  n="$(find "${DATA_DIR}/dbc" -maxdepth 1 -type f -iname '*.dbc' | wc -l)"
  log "dbc files:   ${n}"; (( n >= 200 )) || { log "expected >= 200 dbc files (3.3.5a has ~246)"; errors=$((errors + 1)); }
  n="$(find "${DATA_DIR}/maps" -maxdepth 1 -type f -name '*.map' | wc -l)"
  log "map files:   ${n}"; (( n >= 1000 )) || { log "expected >= 1000 .map files"; errors=$((errors + 1)); }
  n="$(find "${DATA_DIR}/vmaps" -maxdepth 1 -type f -name '*.vmtree' | wc -l)"
  log "vmap trees:  ${n}"; (( n >= 1 )) || { log "no .vmtree files in vmaps/"; errors=$((errors + 1)); }
  n="$(find "${DATA_DIR}/mmaps" -maxdepth 1 -type f -name '*.mmap' | wc -l)"
  log "mmap files:  ${n}"; (( n >= 1 )) || { log "no .mmap files in mmaps/"; errors=$((errors + 1)); }
  if [[ -d "${DATA_DIR}/Cameras" ]]; then
    log "Cameras:     $(find "${DATA_DIR}/Cameras" -type f | wc -l) files"
  else
    log "Cameras/ not present (optional; cinematics camera paths)"
  fi
  f="$(find "${DATA_DIR}/maps" -maxdepth 1 -type f -name '*.map' -print -quit)"
  if [[ -n "$f" && ! -r "$f" ]]; then
    log "map files are not readable by uid $(id -u)"; errors=$((errors + 1))
  fi
  (( errors == 0 )) || die "client data check failed (${errors} problem(s)). See docs/CLIENT_SETUP.md"
  log "client data check passed"
}

start_worldserver() {
  check_client_data
  if [[ "${WOW_CONSOLE_FIFO_ENABLED:-1}" == "1" ]]; then
    mkdir -p "$(dirname "$CONSOLE_FIFO")"
    rm -f "$CONSOLE_FIFO"
    mkfifo -m 0600 "$CONSOLE_FIFO"
    log "console attached to ${CONSOLE_FIFO} (use: wow-console \"server info\")"
    # Opening the FIFO read-write keeps a writer attached forever, so the console never
    # sees EOF (EOF on stdin makes the worldserver shut down).
    exec "$@" 0<>"$CONSOLE_FIFO"
  fi
  exec "$@"
}

main() {
  if [[ "${1:-}" == "--check-binaries" ]]; then
    shift
    check_binaries "$@"
    exit 0
  fi
  if [[ "${1:-}" == "--check-data" ]]; then
    check_client_data_detailed
    exit 0
  fi

  [[ $# -gt 0 ]] || die "no command given"
  local component="${ACORE_COMPONENT:-$1}"

  render_config

  case "$component" in
    authserver)
      require_env AC_LOGIN_DATABASE_INFO
      apply_overrides "${CONF_DIR}/authserver.conf" AUTHSERVER_CONF_OVERRIDES
      ;;
    worldserver)
      require_env AC_LOGIN_DATABASE_INFO AC_WORLD_DATABASE_INFO AC_CHARACTER_DATABASE_INFO AC_PLAYERBOTS_DATABASE_INFO
      apply_overrides "${CONF_DIR}/worldserver.conf" WORLDSERVER_CONF_OVERRIDES
      apply_overrides "${CONF_DIR}/modules/playerbots.conf" PLAYERBOTS_CONF_OVERRIDES
      apply_overrides "${CONF_DIR}/modules/mod_ahbot.conf" AHBOT_CONF_OVERRIDES
      ;;
    dbimport)
      require_env AC_LOGIN_DATABASE_INFO AC_WORLD_DATABASE_INFO AC_CHARACTER_DATABASE_INFO
      apply_overrides "${CONF_DIR}/dbimport.conf" DBIMPORT_CONF_OVERRIDES
      ;;
  esac

  log "starting ${component}"
  if [[ "$component" == "worldserver" ]]; then
    start_worldserver "$@"
  fi
  exec "$@"
}

main "$@"
