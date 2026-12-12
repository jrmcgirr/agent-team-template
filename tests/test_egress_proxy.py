#!/usr/bin/env python3
"""Policy tests for the night egress proxy, plus a live deny on CONNECT."""

from __future__ import annotations

import json
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "night"))
import egress_proxy as proxy  # noqa: E402


def pkt(payload: bytes) -> bytes:
    return f"{len(payload) + 4:04x}".encode() + payload


class PolicyTest(unittest.TestCase):
    def test_receive_pack_allows_a_feature_branch(self) -> None:
        body = pkt(b"0" * 40 + b" " + b"a" * 40 + b" refs/heads/feature\0report-status") + b"0000"
        commands = proxy.parse_receive_pack(body)
        self.assertEqual(commands, [("0" * 40, "a" * 40, "refs/heads/feature")])
        self.assertIsNone(proxy.receive_pack_error(commands or []))

    def test_receive_pack_blocks_main_night_and_delete(self) -> None:
        def one(ref: str, new: str = "b" * 40) -> str | None:
            body = pkt(f"{'a' * 40} {new} {ref}".encode()) + b"0000"
            commands = proxy.parse_receive_pack(body)
            self.assertIsNotNone(commands)
            return proxy.receive_pack_error(commands or [])

        self.assertIn("main", one("refs/heads/main") or "")
        self.assertIn("night", one("refs/heads/night") or "")
        self.assertIn("delete", one("refs/heads/feature", "0" * 40) or "")

    def test_broken_push_is_denied(self) -> None:
        decision = proxy.github_decision("POST", "/owner/repo.git/git-receive-pack", b"not-a-pkt", "owner/repo")
        self.assertFalse(decision.allow)

    def test_merge_and_approval_policy(self) -> None:
        merge = proxy.github_decision("PUT", "/repos/owner/repo/pulls/7/merge", b"{}", "owner/repo")
        self.assertTrue(merge.allow)
        self.assertEqual(merge.check_pr, 7)
        approve = proxy.github_decision(
            "POST",
            "/repos/owner/repo/pulls/7/reviews",
            json.dumps({"event": "APPROVE"}).encode(),
            "owner/repo",
        )
        self.assertFalse(approve.allow)
        opened = proxy.github_decision(
            "POST",
            "/repos/owner/repo/pulls",
            json.dumps({"base": "main"}).encode(),
            "owner/repo",
        )
        self.assertFalse(opened.allow)
        other = proxy.github_decision("GET", "/repos/other/repo/contents/README", b"", "owner/repo")
        self.assertFalse(other.allow)

    def test_protected_merge(self) -> None:
        dirs, exact = proxy.load_protected(Path("scripts/protected-paths.txt"))
        self.assertIsNotNone(proxy.merge_block_reason(["night/loop.sh"], dirs, exact))
        self.assertIsNone(proxy.merge_block_reason(["src/app.py"], dirs, exact))
        self.assertIsNotNone(proxy.merge_block_reason(None, dirs, exact))

    def test_registry_writes_are_blocked(self) -> None:
        self.assertIsNotNone(proxy.host_method_allowed("registry.npmjs.org", "POST"))
        self.assertIsNone(proxy.host_method_allowed("registry.npmjs.org", "GET"))

    def test_connect_deny_and_health(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            config = proxy.ProxyConfig(
                allow={"github.com"},
                protected_dirs=["night/"],
                protected_exact=set(),
                secrets_dir=Path(tmp),
                repo="owner/repo",
                https_only=False,
                ca_crt=Path(tmp) / "ca.crt",
                ca_key=Path(tmp) / "ca.key",
                cert_dir=Path(tmp),
            )
            ready = threading.Event()
            bound: list[int] = []
            thread = threading.Thread(
                target=proxy.serve, args=("127.0.0.1:0", config, ready, bound), daemon=True
            )
            thread.start()
            self.assertTrue(ready.wait(5))
            port = bound[0]
            with socket.create_connection(("127.0.0.1", port), timeout=5) as sock:
                sock.sendall(b"CONNECT evil.example:443 HTTP/1.1\r\nHost: evil.example:443\r\n\r\n")
                data = sock.recv(4096)
            self.assertIn(b"403", data)
            with socket.create_connection(("127.0.0.1", port), timeout=5) as sock:
                sock.sendall(b"GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
                data = b""
                while b"}" not in data:
                    chunk = sock.recv(4096)
                    if not chunk:
                        break
                    data += chunk
            self.assertIn(b'"ok": true', data)
            self.assertNotIn(b"super-secret", data)

    def test_github_app_jwt_verifies(self) -> None:
        openssl = subprocess.run(["openssl", "version"], capture_output=True)
        if openssl.returncode != 0:
            self.skipTest("openssl is not installed")
        with tempfile.TemporaryDirectory() as tmp:
            key = Path(tmp) / "app.pem"
            pub = Path(tmp) / "app.pub"
            subprocess.check_call(
                ["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", str(key)],
                stdout=subprocess.DEVNULL,
            )
            subprocess.check_call(["openssl", "pkey", "-in", str(key), "-pubout", "-out", str(pub)])
            token = proxy.github_app_jwt("12345", key, now=1_700_000_000)
            header, payload, signature = token.split(".")
            signing = f"{header}.{payload}".encode()
            sig_file = Path(tmp) / "sig"
            pad = "=" * (-len(signature) % 4)
            sig_file.write_bytes(__import__("base64").urlsafe_b64decode(signature + pad))
            verified = subprocess.run(
                ["openssl", "dgst", "-sha256", "-verify", str(pub), "-signature", str(sig_file)],
                input=signing,
                capture_output=True,
            )
            self.assertEqual(verified.returncode, 0, verified.stderr.decode())


if __name__ == "__main__":
    unittest.main()
