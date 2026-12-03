#!/usr/bin/env bash
# extract-client-data - generate AzerothCore server data (dbc, maps, Cameras, vmaps, mmaps)
# from YOUR OWN legally obtained WoW 3.3.5a (build 12340) client.
#
# Usage (inside the wow-tools image):
#   extract-client-data --client /client --output /output [--threads N] [--skip-mmaps]
#
#   /client  : read-only mount of the client root folder (the one containing Wow.exe and Data/)
#   /output  : writable directory that will receive dbc/ maps/ Cameras/ vmaps/ mmaps/
#
# Typical duration: maps+dbc ~10 min, vmaps ~20-40 min, mmaps 1-6 h depending on CPU.
# Nothing produced here may be redistributed; it is derived from proprietary client files.
set -euo pipefail

BIN=/azerothcore/env/dist/bin
CLIENT=""
OUTPUT=""
THREADS="${EXTRACT_THREADS:-2}"
SKIP_MMAPS=0

usage() {
  sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --client) CLIENT="$2"; shift 2 ;;
    --output) OUTPUT="$2"; shift 2 ;;
    --threads) THREADS="$2"; shift 2 ;;
    --skip-mmaps) SKIP_MMAPS=1; shift ;;
    -h|--help) usage 0 ;;
    *) echo "unknown argument: $1" >&2; usage 2 ;;
  esac
done

[[ -n "$CLIENT" && -n "$OUTPUT" ]] || usage 2
[[ "$THREADS" =~ ^[0-9]+$ && "$THREADS" -ge 1 ]] || { echo "--threads must be a positive integer" >&2; exit 2; }
[[ -d "$CLIENT/Data" ]] || { echo "ERROR: ${CLIENT}/Data not found - point --client at the WoW 3.3.5a client root" >&2; exit 1; }
ls "$CLIENT"/Data/*.MPQ >/dev/null 2>&1 || ls "$CLIENT"/Data/*.mpq >/dev/null 2>&1 || {
  echo "ERROR: no MPQ archives in ${CLIENT}/Data" >&2; exit 1; }
mkdir -p "$OUTPUT"
[[ -w "$OUTPUT" ]] || { echo "ERROR: ${OUTPUT} is not writable by uid $(id -u)" >&2; exit 1; }

cd "$OUTPUT"
echo "==> [1/4] map_extractor: dbc, maps, Cameras"
"$BIN/map_extractor" -i "$CLIENT" -o "$OUTPUT"

echo "==> [2/4] vmap4_extractor: Buildings"
mkdir -p Buildings
"$BIN/vmap4_extractor" -d "$CLIENT/Data"

echo "==> [3/4] vmap4_assembler: vmaps"
mkdir -p vmaps
"$BIN/vmap4_assembler" Buildings vmaps
rm -rf Buildings

if [[ "$SKIP_MMAPS" == "0" ]]; then
  echo "==> [4/4] mmaps_generator (${THREADS} threads) - this takes a long time"
  mkdir -p mmaps
  # dataDir "./" in the shipped config == current directory (contains maps/ and vmaps/)
  "$BIN/mmaps_generator" --config "$BIN/mmaps-config.yaml" --threads "$THREADS" --silent
else
  echo "==> [4/4] skipped mmaps (--skip-mmaps). The worldserver data check requires mmaps/."
fi

echo "==> done. Contents of ${OUTPUT}:"
for d in dbc maps Cameras vmaps mmaps; do
  if [[ -d "$d" ]]; then
    printf '  %-8s %6s files  %s\n' "$d" "$(find "$d" -type f | wc -l)" "$(du -sh "$d" | cut -f1)"
  else
    printf '  %-8s MISSING\n' "$d"
  fi
done
