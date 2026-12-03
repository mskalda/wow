#!/usr/bin/env python3
"""Minimal WoW 3.3.5a (build 12340) authserver client for smoke tests.

Performs the real SRP6 logon (challenge + proof) against an authserver and fetches the
realm list - exactly what a game client does before it connects to the worldserver.
It proves that an account created by `wow-account` (SRP6 salt/verifier written via SQL)
can log in, without needing a WoW client.

The packet layouts and SRP6 math mirror src/server/apps/authserver/Server/AuthSession.cpp
and src/common/Cryptography/Authentication/SRP6.cpp (all big numbers little-endian).

usage: auth_probe.py HOST PORT USERNAME [--expect-fail] [--expect-realm NAME]
       password is read from stdin (never from argv)
exit:  0 = expectation met, 1 = expectation not met, 2 = protocol/connection error
"""
import argparse
import hashlib
import os
import socket
import struct
import sys

N_HEX = "894B645E89E1535BBDAD5B8B290650530801B18EBFBF5E8FAB3C82872A3E9BB7"
N_INT = int(N_HEX, 16)
G_INT = 7
K_INT = 3
BUILD = 12340


def sha1(*parts: bytes) -> bytes:
    h = hashlib.sha1()
    for p in parts:
        h.update(p)
    return h.digest()


def le_int(b: bytes) -> int:
    return int.from_bytes(b, "little")


def le_bytes(n: int, size: int = 32) -> bytes:
    return n.to_bytes(size, "little")


def sha1_interleave(s: bytes) -> bytes:
    """SRP6::SHA1Interleave - including its skip of leading zero bytes."""
    buf0 = s[0::2]
    buf1 = s[1::2]
    p = 0
    while p < len(s) and s[p] == 0:
        p += 1
    if p & 1:
        p += 1
    p //= 2
    h0 = sha1(buf0[p:])
    h1 = sha1(buf1[p:])
    out = bytearray(40)
    for i in range(20):
        out[2 * i] = h0[i]
        out[2 * i + 1] = h1[i]
    return bytes(out)


def recv_exact(sock: socket.socket, n: int) -> bytes:
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise ConnectionError(f"connection closed after {len(data)}/{n} bytes")
        data += chunk
    return data


def logon_challenge(username: str) -> bytes:
    user = username.upper().encode("ascii")
    body = (
        b"WoW\x00"                      # game name
        + bytes([3, 3, 5])              # version 3.3.5
        + struct.pack("<H", BUILD)
        + b"68x\x00"                    # "x86" reversed
        + b"niW\x00"                    # "Win" reversed
        + b"SUne"                       # "enUS" reversed
        + struct.pack("<I", 0)          # timezone bias
        + bytes([127, 0, 0, 1])         # client ip
        + bytes([len(user)]) + user
    )
    return bytes([0x00, 0x08]) + struct.pack("<H", len(body)) + body


def run(host: str, port: int, username: str, password: str):
    user = username.upper()
    with socket.create_connection((host, port), timeout=10) as s:
        s.settimeout(10)
        s.sendall(logon_challenge(user))
        cmd, _unk, result = recv_exact(s, 3)
        if cmd != 0x00:
            raise ValueError(f"unexpected challenge response opcode {cmd:#x}")
        if result != 0:
            return {"stage": "challenge", "result": result}
        B = recv_exact(s, 32)
        g_len = recv_exact(s, 1)[0]
        g = le_int(recv_exact(s, g_len))
        n_len = recv_exact(s, 1)[0]
        N_bytes = recv_exact(s, n_len)
        salt = recv_exact(s, 32)
        recv_exact(s, 16)                       # version challenge
        flags = recv_exact(s, 1)[0]
        if flags:
            raise ValueError(f"account requires security flags {flags:#x} (PIN/matrix/TOTP)")
        if le_int(N_bytes) != N_INT or g != G_INT:
            raise ValueError("server SRP6 parameters differ from 3.3.5a constants")

        a = le_int(os.urandom(32)) % N_INT
        A = le_bytes(pow(G_INT, a, N_INT))
        u = le_int(sha1(A, B))
        x = le_int(sha1(salt, sha1(f"{user}:{password.upper()}".encode("ascii"))))
        B_int = le_int(B)
        S_int = pow((B_int - K_INT * pow(G_INT, x, N_INT)) % N_INT, a + u * x, N_INT)
        K = sha1_interleave(le_bytes(S_int))
        ng = bytes(p ^ q for p, q in zip(sha1(le_bytes(N_INT)), sha1(bytes([G_INT]))))
        M1 = sha1(ng, sha1(user.encode("ascii")), salt, A, B, K)

        s.sendall(bytes([0x01]) + A + M1 + bytes(20) + bytes([0, 0]))
        cmd, error = recv_exact(s, 2)
        if cmd != 0x01:
            raise ValueError(f"unexpected proof response opcode {cmd:#x}")
        if error != 0:
            return {"stage": "proof", "result": error}
        M2 = recv_exact(s, 20)
        recv_exact(s, 10)                       # account flags, survey id, login flags
        if M2 != sha1(A, M1, K):
            raise ValueError("server proof M2 mismatch")

        s.sendall(bytes([0x10]) + bytes(4))
        cmd = recv_exact(s, 1)[0]
        if cmd != 0x10:
            raise ValueError(f"unexpected realm list opcode {cmd:#x}")
        size = struct.unpack("<H", recv_exact(s, 2))[0]
        payload = recv_exact(s, size)
        count = struct.unpack_from("<H", payload, 4)[0]
        pos = 6
        realms = []
        for _ in range(count):
            rtype, lock, rflags = payload[pos], payload[pos + 1], payload[pos + 2]
            pos += 3
            end = payload.index(b"\x00", pos)
            name = payload[pos:end].decode("utf-8", "replace")
            pos = end + 1
            end = payload.index(b"\x00", pos)
            address = payload[pos:end].decode("ascii", "replace")
            pos = end + 1
            population = struct.unpack_from("<f", payload, pos)[0]
            pos += 4
            chars, tz, rid = payload[pos], payload[pos + 1], payload[pos + 2]
            pos += 3
            if rflags & 0x04:                   # REALM_FLAG_SPECIFYBUILD
                pos += 5
            realms.append({"id": rid, "name": name, "address": address, "type": rtype,
                           "locked": lock, "flags": rflags, "timezone": tz,
                           "characters": chars, "population": round(population, 2)})
        return {"stage": "realmlist", "result": 0, "realms": realms}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("host")
    ap.add_argument("port", type=int)
    ap.add_argument("username")
    ap.add_argument("--expect-fail", action="store_true", help="succeed only if the login is rejected")
    ap.add_argument("--expect-realm", help="realm name that must be in the realm list")
    args = ap.parse_args()
    password = sys.stdin.readline().rstrip("\r\n")

    try:
        res = run(args.host, args.port, args.username, password)
    except (OSError, ValueError, ConnectionError) as exc:
        print(f"auth_probe: ERROR {exc}")
        return 2

    if res["stage"] != "realmlist":
        print(f"auth_probe: login rejected at {res['stage']} (code {res['result']:#04x})")
        return 0 if args.expect_fail else 1
    if args.expect_fail:
        print("auth_probe: login unexpectedly SUCCEEDED")
        return 1
    print(f"auth_probe: login OK, {len(res['realms'])} realm(s)")
    for r in res["realms"]:
        print(f"  realm id={r['id']} name={r['name']!r} address={r['address']} type={r['type']} "
              f"flags={r['flags']:#x} timezone={r['timezone']} locked={r['locked']}")
    if args.expect_realm and not any(r["name"] == args.expect_realm for r in res["realms"]):
        print(f"auth_probe: realm {args.expect_realm!r} NOT in realm list")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
