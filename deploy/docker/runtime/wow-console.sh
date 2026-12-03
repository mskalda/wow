#!/usr/bin/env bash
# wow-console - send one command to the worldserver console (run inside the worldserver
# container, e.g. `docker exec <worldserver> wow-console "server info"`).
#
# The command's output is written by the worldserver to its own stdout, i.e. it appears in
# `docker logs`. The host-side helper deploy/bin/wowctl shows that output automatically.
#
# Do NOT send passwords through the console: the console echoes its input into the
# container log. Use `wowctl account ...` (SRP6 via SQL, no secret in logs) instead.
set -euo pipefail

FIFO="${WOW_CONSOLE_FIFO:-/azerothcore/env/dist/temp/console.fifo}"

if [[ $# -eq 0 ]]; then
  echo "usage: wow-console <command...>    e.g. wow-console server info" >&2
  exit 2
fi

cmd="$*"
# Strip a leading dot: in-game syntax ".server info" == console syntax "server info".
cmd="${cmd#.}"
if [[ "$cmd" == *$'\n'* ]]; then
  echo "wow-console: multi-line commands are not allowed" >&2
  exit 2
fi
case "${cmd,,}" in
  "account create"*|"account set password"*|"account password"*)
    if [[ "${WOW_CONSOLE_ALLOW_SECRETS:-0}" != "1" ]]; then
      echo "wow-console: refusing to send a password through the console (it would be echoed into the logs)." >&2
      echo "             Use 'wowctl account create|password' instead, or set WOW_CONSOLE_ALLOW_SECRETS=1." >&2
      exit 3
    fi
    ;;
esac

if [[ ! -p "$FIFO" ]]; then
  echo "wow-console: console FIFO ${FIFO} not found (is WOW_CONSOLE_FIFO_ENABLED=1 and the worldserver running?)" >&2
  exit 1
fi

# Writing to a FIFO that has a reader attached does not block for short lines.
printf '%s\n' "$cmd" > "$FIFO"
