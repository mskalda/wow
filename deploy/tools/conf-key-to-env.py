#!/usr/bin/env python3
"""Print the AzerothCore environment-variable name for config keys.

Faithful port of IniKeyToEnvVarKey() in src/common/Configuration/Config.cpp:
the worldserver/authserver read an AC_<NAME> environment variable before the value in the
.conf file, for every key it looks up (core and module keys alike).

    $ python3 deploy/tools/conf-key-to-env.py Playerbots.MinRandomBots Rate.XP.Kill
    Playerbots.MinRandomBots  ->  AC_PLAYERBOTS_MIN_RANDOM_BOTS
    Rate.XP.Kill              ->  AC_RATE_XP_KILL
"""
import sys


def ini_key_to_env(key: str) -> str:
    out = []
    n = len(key)
    for i, curr in enumerate(key):
        if curr in " .-":
            out.append("_")
            continue
        if i != n - 1:
            nxt = key[i + 1]
            # "aB" -> "A_B"
            if not curr.isupper() and nxt.isupper():
                out.append(curr.upper() + "_")
                continue
            curr_num = curr.isdigit()
            next_num = nxt.isdigit()
            # "a1" -> "A_1"
            if not curr_num and next_num:
                out.append(curr.upper() + "_")
                continue
            # "1a" -> "1_A"
            if curr_num and not next_num:
                out.append(curr.upper() + "_")
                continue
        out.append(curr.upper())
    return "AC_" + "".join(out)


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    width = max(len(k) for k in sys.argv[1:])
    for k in sys.argv[1:]:
        print(f"{k:<{width}}  ->  {ini_key_to_env(k)}")
