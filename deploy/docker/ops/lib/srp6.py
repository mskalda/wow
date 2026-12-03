#!/usr/bin/env python3
"""SRP6 registration data for AzerothCore accounts (WoW 3.3.5a, build 12340).

Mirrors Acore::Crypto::SRP6::MakeRegistrationData / CalculateVerifier
(src/common/Cryptography/Authentication/SRP6.cpp):

    v = g ^ SHA1(salt || SHA1(UPPER(user) ":" UPPER(pass))) mod N     (g = 7)

Byte order follows the core: the SHA1 digest is read as a little-endian integer, and the
verifier is stored as 32 little-endian bytes. Salt is 32 random bytes.

Usage:
    srp6.py make USERNAME          < password on stdin (first line)
        -> prints "<salt_hex> <verifier_hex>"
    srp6.py verify USERNAME SALT_HEX VERIFIER_HEX   < password on stdin
        -> exit 0 if the password matches
The password is never accepted on the command line.
"""
import hashlib
import hmac
import secrets
import sys

N = int("894B645E89E1535BBDAD5B8B290650530801B18EBFBF5E8FAB3C82872A3E9BB7", 16)
G = 7
MAX_ACCOUNT_STR = 17  # src/server/game/Accounts/AccountMgr.h
MAX_PASS_STR = 16


def calculate_verifier(username: str, password: str, salt: bytes) -> bytes:
    inner = hashlib.sha1(f"{username.upper()}:{password.upper()}".encode("utf-8")).digest()
    x = int.from_bytes(hashlib.sha1(salt + inner).digest(), "little")
    return pow(G, x, N).to_bytes(32, "little")


def read_password() -> str:
    line = sys.stdin.readline()
    if not line:
        sys.exit("srp6: no password on stdin")
    pw = line.rstrip("\r\n")
    if not 1 <= len(pw) <= MAX_PASS_STR:
        sys.exit(f"srp6: password must be 1-{MAX_PASS_STR} characters")
    if not all(33 <= ord(c) <= 126 for c in pw):
        sys.exit("srp6: password must be printable ASCII without spaces")
    return pw


def check_username(user: str) -> str:
    if not (1 <= len(user) <= MAX_ACCOUNT_STR and user.isascii() and user.isalnum()):
        sys.exit(f"srp6: username must be 1-{MAX_ACCOUNT_STR} ASCII letters/digits")
    return user.upper()


def main() -> None:
    if len(sys.argv) == 3 and sys.argv[1] == "make":
        user = check_username(sys.argv[2])
        salt = secrets.token_bytes(32)
        verifier = calculate_verifier(user, read_password(), salt)
        print(salt.hex(), verifier.hex())
    elif len(sys.argv) == 5 and sys.argv[1] == "verify":
        user = check_username(sys.argv[2])
        salt = bytes.fromhex(sys.argv[3])
        expected = bytes.fromhex(sys.argv[4])
        ok = hmac.compare_digest(calculate_verifier(user, read_password(), salt), expected)
        sys.exit(0 if ok else 1)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
