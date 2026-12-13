#!/usr/bin/env python3
"""Local egress proxy for the night container.

The agent process talks only to 127.0.0.1. This process, running as a different
user, is the one that holds GitHub and model credentials and the only one
allowed to open outside connections. It:

- allows CONNECT only to hostnames in the allowlist (not GitHub's IP ranges)
- injects credentials from root-owned files the agent cannot read
- refuses pushes to main or night, ref deletes, pull-request approvals,
  and merges of protected paths
- answers GET /health with booleans, never secret values

`--https-only` (used in the container) rejects CONNECT to any port but 443.
Tests omit it so they can use a local TLS port.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import select
import socket
import ssl
import subprocess
import threading
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable

GET_ONLY_HOSTS = {
    "codeload.github.com",
    "objects.githubusercontent.com",
    "raw.githubusercontent.com",
    "release-assets.githubusercontent.com",
    "uploads.github.com",
    "registry.npmjs.org",
    "pypi.org",
    "files.pythonhosted.org",
}
MODEL_HOSTS = {
    "api.anthropic.com",
    "api.openai.com",
    "auth.openai.com",
    "chatgpt.com",
    "generativelanguage.googleapis.com",
    "oauth2.googleapis.com",
    "accounts.google.com",
    "api.x.ai",
}
GITHUB_HOSTS = {"github.com", "api.github.com"}
ZERO_OID = "0" * 40
MAX_INSPECT = 8 * 1024 * 1024
RECEIVE_PREFIX = 256 * 1024


@dataclass
class Decision:
    allow: bool
    reason: str = ""
    check_pr: int | None = None
    path: str = ""


@dataclass
class ProxyConfig:
    allow: set[str]
    protected_dirs: list[str]
    protected_exact: set[str]
    secrets_dir: Path
    repo: str
    https_only: bool
    ca_crt: Path
    ca_key: Path
    cert_dir: Path
    upstream_ca: str | None = None
    certs: dict[str, tuple[str, str]] = field(default_factory=dict)
    cert_lock: threading.Lock = field(default_factory=threading.Lock)


def load_hosts(paths: Iterable[Path]) -> set[str]:
    hosts: set[str] = set()
    for path in paths:
        if not path.is_file():
            continue
        for line in path.read_text().splitlines():
            line = line.split("#", 1)[0].strip().lower().rstrip(".")
            if line:
                hosts.add(line)
    return hosts


def load_protected(path: Path) -> tuple[list[str], set[str]]:
    dirs: list[str] = []
    exact: set[str] = set()
    if not path.is_file():
        return dirs, exact
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.endswith("/"):
            dirs.append(line)
        else:
            exact.add(line)
    return dirs, exact


def is_protected(path: str, dirs: list[str], exact: set[str]) -> bool:
    rel = path[2:] if path.startswith("./") else path
    if rel in exact or path in exact:
        return True
    for prefix in dirs:
        if rel.startswith(prefix) or path.startswith(prefix):
            return True
    return False


def read_secret(directory: Path, name: str) -> str | None:
    path = directory / name
    if not path.is_file():
        return None
    value = path.read_text().strip()
    return value or None


def iter_pkt_lines(body: bytes):
    index = 0
    while index + 4 <= len(body):
        try:
            size = int(body[index : index + 4], 16)
        except ValueError:
            return
        if size == 0:
            yield b""
            return
        if size < 4 or index + size > len(body):
            return
        yield body[index + 4 : index + size]
        index += size


def parse_receive_pack(body: bytes) -> list[tuple[str, str, str]] | None:
    """Return ref updates, or None when the command section is not intact."""
    commands: list[tuple[str, str, str]] = []
    saw_flush = False
    for pkt in iter_pkt_lines(body):
        if pkt == b"":
            saw_flush = True
            break
        line = pkt.split(b"\0", 1)[0].decode("utf-8", "replace").strip()
        parts = line.split()
        if len(parts) >= 3:
            commands.append((parts[0], parts[1], parts[2]))
    if not saw_flush:
        return None
    return commands


def receive_pack_error(commands: list[tuple[str, str, str]]) -> str | None:
    for old, new, ref in commands:
        if ref in {"refs/heads/main", "refs/heads/night"}:
            return f"refusing to update {ref}"
        if new == ZERO_OID:
            return f"refusing to delete {ref}"
        if not ref.startswith("refs/heads/"):
            return f"refusing to update {ref}"
        if old != ZERO_OID and ref.startswith("refs/heads/"):
            # A non-fast-forward is not visible in the pkt-line. The wrapper and
            # the GitHub ruleset reject force-pushes; new branches use a zero old oid.
            continue
    return None


def _repo_from_path(path: str) -> str | None:
    api = re.match(r"^/repos/([^/]+)/([^/]+)(?:/|$)", path)
    if api:
        return f"{api.group(1)}/{api.group(2)}"
    git = re.match(r"^/([^/]+)/([^/]+?)(?:\.git)?(?:/|$)", path)
    if git and git.group(1) not in {"repos", "login", "user", "orgs", "search", "graphql", "gists"}:
        return f"{git.group(1)}/{git.group(2)}"
    return None


def github_decision(method: str, path: str, body: bytes, repo: str) -> Decision:
    """Decide a github.com or api.github.com request. path has no query."""
    query_path = path
    named = _repo_from_path(query_path)
    if named and named.lower() != repo.lower():
        return Decision(False, f"refusing request for {named}; this token is for {repo}")
    if method not in {"GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"}:
        return Decision(False, f"refusing method {method}")
    if query_path.startswith("/gists") and method != "GET":
        return Decision(False, "refusing gist writes")
    if "/rulesets" in query_path and method != "GET":
        return Decision(False, "refusing ruleset changes")
    if re.search(r"/branches/[^/]+/protection", query_path) and method != "GET":
        return Decision(False, "refusing branch-protection changes")
    if method == "DELETE" and re.search(r"/git/refs/heads/(main|night)$", query_path):
        return Decision(False, "refusing to delete main or night")
    if method == "POST" and query_path in {"/graphql", "/graphql/"}:
        text = body.decode("utf-8", "replace")
        if "mergePullRequest" in text or ("addPullRequestReview" in text and "APPROVE" in text):
            return Decision(False, "refusing a GraphQL merge or approval")
    merge = re.fullmatch(r"/repos/[^/]+/[^/]+/pulls/(\d+)/merge", query_path)
    if merge and method in {"PUT", "POST"}:
        return Decision(True, check_pr=int(merge.group(1)), path=query_path)
    review = re.fullmatch(r"/repos/[^/]+/[^/]+/pulls/\d+/reviews", query_path)
    if review and method == "POST":
        try:
            event = str(json.loads(body.decode() or "{}").get("event", "")).upper()
        except json.JSONDecodeError:
            return Decision(False, "refusing an unreadable review body")
        if event == "APPROVE":
            return Decision(False, "agents cannot approve pull requests")
    create = re.fullmatch(r"/repos/[^/]+/[^/]+/pulls", query_path)
    if create and method == "POST":
        try:
            base = str(json.loads(body.decode() or "{}").get("base", ""))
        except json.JSONDecodeError:
            return Decision(False, "refusing an unreadable pull-request body")
        if base in {"main", "refs/heads/main"}:
            return Decision(False, "night agents open pull requests into night, not main")
    if method == "POST" and query_path.endswith("/git-receive-pack"):
        commands = parse_receive_pack(body)
        if commands is None:
            return Decision(False, "refusing a git push whose ref update was not intact")
        error = receive_pack_error(commands)
        if error:
            return Decision(False, error)
    return Decision(True, path=query_path)


def merge_block_reason(paths: list[str] | None, dirs: list[str], exact: set[str]) -> str | None:
    if paths is None:
        return "refusing merge; could not list every file in the pull request"
    for path in paths:
        if is_protected(path, dirs, exact):
            return f"refusing merge of protected path {path}"
    return None


def host_method_allowed(host: str, method: str) -> str | None:
    if host in GET_ONLY_HOSTS and method not in {"GET", "HEAD"}:
        return f"refusing {method} to {host}"
    if host in MODEL_HOSTS and method not in {"GET", "HEAD", "POST"}:
        return f"refusing {method} to {host}"
    if host == "app.beadhub.ai":
        return None
    return None


def decide_request(host: str, method: str, path: str, body: bytes, config: ProxyConfig) -> Decision:
    host = host.lower().rstrip(".")
    if host not in config.allow:
        return Decision(False, f"host {host} is not on the egress allowlist")
    bare, _, _query = path.partition("?")
    method_error = host_method_allowed(host, method)
    if method_error:
        return Decision(False, method_error)
    if host in GITHUB_HOSTS:
        if not config.repo:
            return Decision(False, "REPO is not set; refusing GitHub")
        return github_decision(method, bare, body, config.repo)
    return Decision(True, path=path)


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def github_app_jwt(app_id: str, key_path: Path, now: int | None = None) -> str:
    import time

    issued = int(time.time() if now is None else now)
    header = b64url(b'{"alg":"RS256","typ":"JWT"}')
    payload = b64url(
        json.dumps({"iat": issued - 60, "exp": issued + 540, "iss": app_id}, separators=(",", ":")).encode()
    )
    signing = f"{header}.{payload}".encode()
    signature = subprocess.check_output(
        ["openssl", "dgst", "-sha256", "-sign", str(key_path), "-binary"],
        input=signing,
    )
    return signing.decode() + "." + b64url(signature)


def refresh_github_app_token(config: ProxyConfig) -> None:
    app_id = read_secret(config.secrets_dir, "github_app_id")
    installation = read_secret(config.secrets_dir, "github_app_installation_id")
    key = config.secrets_dir / "github_app.pem"
    if not app_id or not installation or not key.is_file():
        return
    token_jwt = github_app_jwt(app_id, key)
    request = urllib.request.Request(
        f"https://api.github.com/app/installations/{installation}/access_tokens",
        data=b"",
        method="POST",
        headers={
            "Authorization": f"Bearer {token_jwt}",
            "Accept": "application/vnd.github+json",
            "User-Agent": "night-egress-proxy",
        },
    )
    with urllib.request.urlopen(request, timeout=20) as response:
        payload = json.load(response)
    token = str(payload["token"])
    target = config.secrets_dir / "github_token"
    temporary = target.with_suffix(".tmp")
    temporary.write_text(token)
    os.chmod(temporary, 0o600)
    os.replace(temporary, target)


def _credential_headers(host: str, config: ProxyConfig) -> list[tuple[str, str]]:
    secrets = config.secrets_dir
    if host in GITHUB_HOSTS:
        token = read_secret(secrets, "github_token")
        if token:
            return [("Authorization", f"Bearer {token}")]
    if host == "api.anthropic.com":
        key = read_secret(secrets, "anthropic_api_key")
        if key:
            return [("x-api-key", key)]
        oauth = read_secret(secrets, "anthropic_oauth_token")
        if oauth:
            return [("Authorization", f"Bearer {oauth}")]
    if host in {"api.openai.com", "chatgpt.com"}:
        key = read_secret(secrets, "openai_api_key")
        if key:
            return [("Authorization", f"Bearer {key}")]
    if host == "generativelanguage.googleapis.com":
        key = read_secret(secrets, "gemini_api_key")
        if key:
            return [("x-goog-api-key", key)]
    if host == "api.x.ai":
        key = read_secret(secrets, "xai_api_key")
        if key:
            return [("Authorization", f"Bearer {key}")]
    return []


def rewrite_path(host: str, path: str, config: ProxyConfig) -> str:
    if host != "generativelanguage.googleapis.com" or "key=" not in path:
        return path
    key = read_secret(config.secrets_dir, "gemini_api_key")
    if not key:
        return path
    quoted = urllib.parse.quote(key, safe="")
    return re.sub(r"([?&])key=[^&]*", lambda match: f"{match.group(1)}key={quoted}", path)


def rewrite_headers(host: str, headers: list[tuple[str, str]], config: ProxyConfig) -> list[tuple[str, str]]:
    drop = {
        "authorization",
        "proxy-authorization",
        "proxy-connection",
        "connection",
        "x-api-key",
        "x-goog-api-key",
    }
    rewritten: list[tuple[str, str]] = []
    saw_host = False
    for name, value in headers:
        lower = name.lower()
        if lower in drop:
            continue
        if lower == "host":
            rewritten.append(("Host", host))
            saw_host = True
            continue
        rewritten.append((name, value))
    if not saw_host:
        rewritten.append(("Host", host))
    rewritten.extend(_credential_headers(host, config))
    rewritten.append(("Connection", "close"))
    return rewritten


def issue_certificate(host: str, config: ProxyConfig) -> tuple[str, str]:
    with config.cert_lock:
        cached = config.certs.get(host)
        if cached:
            return cached
        config.cert_dir.mkdir(parents=True, exist_ok=True)
        key = config.cert_dir / f"{host}.key"
        crt = config.cert_dir / f"{host}.crt"
        csr = config.cert_dir / f"{host}.csr"
        serial = config.cert_dir / "ca.srl"
        subprocess.check_call(
            [
                "openssl",
                "req",
                "-new",
                "-nodes",
                "-newkey",
                "rsa:2048",
                "-keyout",
                str(key),
                "-out",
                str(csr),
                "-subj",
                f"/CN={host}",
                "-addext",
                f"subjectAltName=DNS:{host}",
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        subprocess.check_call(
            [
                "openssl",
                "x509",
                "-req",
                "-in",
                str(csr),
                "-CA",
                str(config.ca_crt),
                "-CAkey",
                str(config.ca_key),
                "-CAserial",
                str(serial),
                "-CAcreateserial",
                "-out",
                str(crt),
                "-days",
                "2",
                "-copy_extensions",
                "copy",
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        config.certs[host] = (str(crt), str(key))
        return config.certs[host]


def _read_headers(sock: socket.socket) -> tuple[bytes, bytes]:
    data = b""
    while b"\r\n\r\n" not in data:
        chunk = sock.recv(4096)
        if not chunk:
            break
        data += chunk
        if len(data) > 64 * 1024:
            raise ValueError("headers too large")
    if b"\r\n\r\n" not in data:
        raise ValueError("incomplete headers")
    head, rest = data.split(b"\r\n\r\n", 1)
    return head, rest


def _header_map(head: bytes) -> list[tuple[str, str]]:
    lines = head.decode("iso-8859-1").split("\r\n")
    pairs: list[tuple[str, str]] = []
    for line in lines[1:]:
        if ":" not in line:
            continue
        name, value = line.split(":", 1)
        pairs.append((name.strip(), value.strip()))
    return pairs


def _content_length(headers: list[tuple[str, str]]) -> int | None:
    for name, value in headers:
        if name.lower() == "content-length":
            return int(value)
    return None


def _read_exact(sock: socket.socket, remaining: int, prefix: bytes) -> bytes:
    buf = bytearray(prefix)
    while len(buf) < remaining:
        chunk = sock.recv(min(65536, remaining - len(buf)))
        if not chunk:
            break
        buf += chunk
    return bytes(buf)


def _write_response(sock: socket.socket, status: int, message: str) -> None:
    body = message.encode()
    raw = (
        f"HTTP/1.1 {status} {message}\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n"
    ).encode() + body
    sock.sendall(raw)


def _send_upstream(upstream: socket.socket, method: str, path: str, headers: list[tuple[str, str]], body: bytes) -> None:
    lines = [f"{method} {path} HTTP/1.1"]
    for name, value in headers:
        if name.lower() == "content-length":
            continue
        lines.append(f"{name}: {value}")
    lines.append(f"Content-Length: {len(body)}")
    upstream.sendall(("\r\n".join(lines) + "\r\n\r\n").encode("iso-8859-1") + body)


def _relay(source: socket.socket, dest: socket.socket) -> None:
    while True:
        ready, _, _ = select.select([source], [], [], 60)
        if not ready:
            return
        chunk = source.recv(65536)
        if not chunk:
            return
        dest.sendall(chunk)


def _open_upstream(host: str, port: int, config: ProxyConfig) -> ssl.SSLSocket:
    raw = socket.create_connection((host, port), timeout=30)
    context = ssl.create_default_context()
    if config.upstream_ca:
        context.load_verify_locations(config.upstream_ca)
    return context.wrap_socket(raw, server_hostname=host)


def _fetch_pr_files(repo: str, number: int, token: str | None) -> list[str] | None:
    if not token:
        return None
    url = f"https://api.github.com/repos/{repo}/pulls/{number}/files?per_page=100"
    paths: list[str] = []
    for _ in range(5):
        request = urllib.request.Request(
            url,
            headers={
                "Authorization": f"Bearer {token}",
                "Accept": "application/vnd.github+json",
                "User-Agent": "night-egress-proxy",
            },
        )
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                payload = json.load(response)
                link = response.headers.get("Link", "")
        except (urllib.error.URLError, json.JSONDecodeError, TimeoutError):
            return None
        if not isinstance(payload, list):
            return None
        for item in payload:
            if isinstance(item, dict) and "filename" in item:
                paths.append(str(item["filename"]))
        match = re.search(r"<([^>]+)>;\s*rel=\"next\"", link)
        if not match:
            return paths
        url = match.group(1)
    return None


def _handle_http(sock: socket.socket, host: str, port: int, config: ProxyConfig) -> None:
    head, rest = _read_headers(sock)
    request_line = head.split(b"\r\n", 1)[0].decode("iso-8859-1")
    parts = request_line.split(" ")
    if len(parts) < 2:
        _write_response(sock, 400, "bad request")
        return
    method, path = parts[0], parts[1]
    headers = _header_map(head)
    length = _content_length(headers)
    if length is None:
        body = rest
    elif length > MAX_INSPECT:
        _write_response(sock, 403, "request body too large")
        return
    else:
        body = _read_exact(sock, length, rest)
        if len(body) != length:
            _write_response(sock, 400, "short body")
            return
    path = rewrite_path(host, path, config)
    decision = decide_request(host, method, path, body, config)
    if decision.allow and decision.check_pr is not None:
        files = _fetch_pr_files(config.repo, decision.check_pr, read_secret(config.secrets_dir, "github_token"))
        reason = merge_block_reason(files, config.protected_dirs, config.protected_exact)
        if reason:
            decision = Decision(False, reason)
    if not decision.allow:
        safe = path.split("?", 1)[0]
        print(f"deny host={host} method={method} path={safe} reason={decision.reason}", flush=True)
        _write_response(sock, 403, decision.reason or "denied")
        return
    upstream = _open_upstream(host, port, config)
    try:
        _send_upstream(upstream, method, path, rewrite_headers(host, headers, config), body)
        _relay(upstream, sock)
    finally:
        upstream.close()


def _health(config: ProxyConfig) -> bytes:
    secrets = config.secrets_dir
    body = {
        "ok": True,
        "github": bool(read_secret(secrets, "github_token") or read_secret(secrets, "github_app_id")),
        "anthropic": bool(read_secret(secrets, "anthropic_api_key") or read_secret(secrets, "anthropic_oauth_token")),
        "openai": bool(read_secret(secrets, "openai_api_key")),
        "gemini": bool(read_secret(secrets, "gemini_api_key")),
        "xai": bool(read_secret(secrets, "xai_api_key")),
    }
    return json.dumps(body).encode()


def _serve_connect(client: socket.socket, config: ProxyConfig, target: str) -> None:
    if ":" in target:
        host, port_text = target.rsplit(":", 1)
        try:
            port = int(port_text)
        except ValueError:
            _write_response(client, 400, "bad port")
            return
    else:
        host, port = target, 443
    host = host.lower().rstrip(".")
    if config.https_only and port != 443:
        _write_response(client, 403, "only port 443 is allowed")
        return
    if host not in config.allow:
        print(f"deny host={host} reason=not-allowlisted", flush=True)
        _write_response(client, 403, f"host {host} is not on the egress allowlist")
        return
    cert, key = issue_certificate(host, config)
    client.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(certfile=cert, keyfile=key)
    tls = context.wrap_socket(client, server_side=True)
    try:
        _handle_http(tls, host, port, config)
    finally:
        tls.close()


def serve(
    listen: str,
    config: ProxyConfig,
    ready: threading.Event | None = None,
    bound_port: list[int] | None = None,
) -> None:
    host, port_text = listen.rsplit(":", 1)
    port = int(port_text)

    def token_refresh() -> None:
        import time

        while True:
            try:
                refresh_github_app_token(config)
            except (OSError, urllib.error.URLError, subprocess.CalledProcessError, KeyError, json.JSONDecodeError):
                print("github app token refresh failed", flush=True)
            time.sleep(45 * 60)

    if (config.secrets_dir / "github_app.pem").is_file():
        threading.Thread(target=token_refresh, daemon=True).start()

    # The health server and the CONNECT proxy share one listening socket by
    # peeking at the first line. A second port would be another thing to allow.
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind((host, port))
    sock.listen(64)
    if bound_port is not None:
        bound_port.append(sock.getsockname()[1])
    if ready is not None:
        ready.set()
    print(f"egress proxy listening on {host}:{sock.getsockname()[1]}", flush=True)
    while True:
        client, _addr = sock.accept()
        threading.Thread(target=_dispatch, args=(client, config), daemon=True).start()


def _dispatch(client: socket.socket, config: ProxyConfig) -> None:
    try:
        client.settimeout(30)
        peek = b""
        while b"\r\n" not in peek and len(peek) < 4096:
            chunk = client.recv(1)
            if not chunk:
                return
            peek += chunk
        line = peek.split(b"\r\n", 1)[0].decode("iso-8859-1", "replace")
        parts = line.split(" ")
        if len(parts) >= 2 and parts[0] == "CONNECT":
            # Put the first line back by wrapping the socket in a reader that
            # replays the bytes already consumed. recv(1) consumed the whole line
            # plus we stopped at \r\n, so we still need the rest of the headers.
            _replay_connect(client, peek, parts[1], config)
            return
        replay = _ReplaySocket(client, peek)
        if parts and parts[0] == "GET":
            _serve_health_replay(replay, config)
            return
        _write_response(client, 400, "use CONNECT for https")
    except (OSError, ssl.SSLError, ValueError) as exc:
        print(f"proxy client closed err={type(exc).__name__}", flush=True)
    finally:
        try:
            client.close()
        except OSError:
            pass


class _ReplaySocket:
    def __init__(self, sock: socket.socket, prefix: bytes) -> None:
        self._sock = sock
        self._prefix = prefix

    def recv(self, size: int) -> bytes:
        if self._prefix:
            chunk = self._prefix[:size]
            self._prefix = self._prefix[len(chunk) :]
            return chunk
        return self._sock.recv(size)

    def sendall(self, data: bytes) -> None:
        self._sock.sendall(data)

    def close(self) -> None:
        self._sock.close()

    def settimeout(self, value: float) -> None:
        self._sock.settimeout(value)

    def fileno(self) -> int:
        return self._sock.fileno()


def _replay_connect(client: socket.socket, peeked: bytes, target: str, config: ProxyConfig) -> None:
    # peeked includes the request line and its trailing CR LF start. Drain the
    # rest of the CONNECT headers before the TLS handshake.
    buffered = peeked
    while b"\r\n\r\n" not in buffered:
        chunk = client.recv(4096)
        if not chunk:
            return
        buffered += chunk
        if len(buffered) > 65536:
            _write_response(client, 400, "headers too large")
            return
    _serve_connect(client, config, target)


def _serve_health_replay(replay: _ReplaySocket, config: ProxyConfig) -> None:
    head, _rest = _read_headers(replay)  # type: ignore[arg-type]
    line = head.split(b"\r\n", 1)[0].decode("iso-8859-1")
    path = line.split(" ")[1] if " " in line else ""
    if path.split("?", 1)[0] != "/health":
        _write_response(replay, 404, "not found")  # type: ignore[arg-type]
        return
    payload = _health(config)
    raw = (
        b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: "
        + str(len(payload)).encode()
        + b"\r\nConnection: close\r\n\r\n"
        + payload
    )
    replay.sendall(raw)


def build_config(args: argparse.Namespace) -> ProxyConfig:
    allow_paths = [Path(path) for path in args.allow_file]
    protected_dirs, protected_exact = load_protected(Path(args.protected))
    return ProxyConfig(
        allow=load_hosts(allow_paths),
        protected_dirs=protected_dirs,
        protected_exact=protected_exact,
        secrets_dir=Path(args.secrets),
        repo=args.repo or "",
        https_only=args.https_only,
        ca_crt=Path(args.ca_crt),
        ca_key=Path(args.ca_key),
        cert_dir=Path(args.cert_dir),
        upstream_ca=args.upstream_ca,
    )


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="night egress proxy")
    parser.add_argument("--listen", default="127.0.0.1:8888")
    parser.add_argument("--allow-file", action="append", required=True)
    parser.add_argument("--protected", required=True)
    parser.add_argument("--secrets", required=True)
    parser.add_argument("--ca-crt", required=True)
    parser.add_argument("--ca-key", required=True)
    parser.add_argument("--cert-dir", required=True)
    parser.add_argument("--repo", default=os.environ.get("REPO", ""))
    parser.add_argument("--https-only", action="store_true")
    parser.add_argument("--upstream-ca", default=None)
    return parser.parse_args(argv)


if __name__ == "__main__":
    args = parse_args()
    serve(args.listen, build_config(args))
