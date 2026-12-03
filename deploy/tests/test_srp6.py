#!/usr/bin/env python3
"""Unit tests: account SRP6 data (ops/lib/srp6.py) against a server-side model of
Acore::Crypto::SRP6 and the client side used by auth_probe.py.

The end-to-end proof against the real authserver is in deploy/tests/stack-test.sh.
run: python3 deploy/tests/test_srp6.py
"""
import importlib.util
import os
import pathlib
import subprocess
import sys
import unittest

HERE = pathlib.Path(__file__).resolve().parent
SRP6_PY = HERE.parent / "docker/ops/lib/srp6.py"


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


probe = load("auth_probe", HERE / "auth_probe.py")
srp6 = load("srp6", SRP6_PY)
N, G, K = probe.N_INT, probe.G_INT, probe.K_INT


def server_verify(user, salt, verifier, A, M1, b):
    """Model of SRP6::VerifyChallengeResponse (server side)."""
    v = probe.le_int(verifier)
    B = probe.le_bytes((K * v + pow(G, b, N)) % N)
    u = probe.le_int(probe.sha1(A, B))
    S = pow(probe.le_int(A) * pow(v, u, N), b, N)
    key = probe.sha1_interleave(probe.le_bytes(S))
    ng = bytes(p ^ q for p, q in zip(probe.sha1(probe.le_bytes(N)), probe.sha1(bytes([G]))))
    return probe.sha1(ng, probe.sha1(user.encode()), salt, A, B, key) == M1, B, key


def client_proof(user, password, salt, B, a):
    A = probe.le_bytes(pow(G, a, N))
    u = probe.le_int(probe.sha1(A, B))
    x = probe.le_int(probe.sha1(salt, probe.sha1(f"{user}:{password.upper()}".encode())))
    S = pow((probe.le_int(B) - K * pow(G, x, N)) % N, a + u * x, N)
    key = probe.sha1_interleave(probe.le_bytes(S))
    ng = bytes(p ^ q for p, q in zip(probe.sha1(probe.le_bytes(N)), probe.sha1(bytes([G]))))
    return A, probe.sha1(ng, probe.sha1(user.encode()), salt, A, B, key), key


class SRP6Test(unittest.TestCase):
    def roundtrip(self, user, stored_pw, login_pw):
        salt = os.urandom(32)
        verifier = srp6.calculate_verifier(user, stored_pw, salt)
        b = probe.le_int(os.urandom(32))
        v = probe.le_int(verifier)
        B = probe.le_bytes((K * v + pow(G, b, N)) % N)
        A, M1, ckey = client_proof(user.upper(), login_pw, salt, B, probe.le_int(os.urandom(32)) % N)
        ok, _, skey = server_verify(user.upper(), salt, verifier, A, M1, b)
        return ok and ckey == skey

    def test_correct_password_many(self):
        for i in range(100):
            self.assertTrue(self.roundtrip(f"USER{i}", f"Secret{i}!", f"Secret{i}!"))

    def test_password_case_insensitive_like_core(self):
        self.assertTrue(self.roundtrip("ALICE", "MyPass12", "mypass12"))

    def test_wrong_password(self):
        for i in range(20):
            self.assertFalse(self.roundtrip("BOB", "right-one", f"wrong{i}"))

    def test_interleave_skips_leading_zeros_like_core(self):
        s = bytes(3) + os.urandom(29)
        k = probe.sha1_interleave(s)
        # p = 3 -> odd -> 4 -> offset 2 into each half
        self.assertEqual(k[0::2], probe.sha1(s[0::2][2:]))
        self.assertEqual(k[1::2], probe.sha1(s[1::2][2:]))

    def run_cli(self, args, stdin):
        return subprocess.run([sys.executable, str(SRP6_PY), *args], input=stdin,
                              capture_output=True, text=True)

    def test_cli_make_verify(self):
        out = self.run_cli(["make", "carol"], "Pa55word\n")
        self.assertEqual(out.returncode, 0, out.stderr)
        salt, ver = out.stdout.split()
        self.assertEqual(len(salt), 64)
        self.assertEqual(len(ver), 64)
        self.assertEqual(self.run_cli(["verify", "CAROL", salt, ver], "pa55word\n").returncode, 0)
        self.assertNotEqual(self.run_cli(["verify", "CAROL", salt, ver], "other\n").returncode, 0)

    def test_cli_rejects_bad_input(self):
        self.assertNotEqual(self.run_cli(["make", "carol"], "has space\n").returncode, 0)
        self.assertNotEqual(self.run_cli(["make", "carol"], "x" * 17 + "\n").returncode, 0)
        self.assertNotEqual(self.run_cli(["make", "bad-name"], "ok\n").returncode, 0)
        self.assertNotEqual(self.run_cli(["make", "a" * 18], "ok\n").returncode, 0)

    def test_password_never_on_argv(self):
        self.assertNotEqual(self.run_cli(["make", "dave", "secret"], "").returncode, 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
