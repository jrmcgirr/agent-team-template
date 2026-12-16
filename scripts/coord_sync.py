#!/usr/bin/env python3
"""Publish coordination/mail and coordination/locks without checking the branch out.

The coordination branch is an untrusted mailbox. Reading it with checkout would
run whatever hooks that tree contains. This script uses git plumbing only:
fetch, ls-tree, cat-file, hash-object, mktree, commit-tree, and push of a ref.
Only regular-file blobs at coordination/mail/<safe>.json and
coordination/locks/<safe>.json are read or written.

A lock or mail record whose holder/from is this machine must carry an HMAC
from .agent-team/lock-secret. Anyone else can still put their own name in the
file; that name is not authenticated. They cannot publish a record as us.
"""
import hashlib
import hmac
import json
import os
import re
import subprocess
import sys
from pathlib import Path

SAFE_NAME = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9._-]{0,64}\.json$")
MAX_BLOB = 100_000


def git(root, *args, check=True, input_bytes=None):
    env = os.environ.copy()
    env.setdefault("GIT_AUTHOR_NAME", "coord")
    env.setdefault("GIT_AUTHOR_EMAIL", "coord@localhost")
    env.setdefault("GIT_COMMITTER_NAME", env["GIT_AUTHOR_NAME"])
    env.setdefault("GIT_COMMITTER_EMAIL", env["GIT_AUTHOR_EMAIL"])
    proc = subprocess.run(
        ["git", *args],
        cwd=root,
        env=env,
        input=input_bytes,
        capture_output=True,
    )
    if check and proc.returncode != 0:
        err = proc.stderr.decode("utf-8", "replace").strip()
        raise SystemExit(f"ERROR: git {' '.join(args)} failed: {err}")
    return proc


def holder():
    return os.environ.get("COORD_ALIAS") or os.environ.get("USER") or "agent"


def secret_path(root: Path) -> Path:
    return root / ".agent-team" / "lock-secret"


def load_secret(root: Path) -> bytes:
    path = secret_path(root)
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.is_symlink():
        raise SystemExit("ERROR: refusing to read a symlink lock secret")
    if not path.exists():
        fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        try:
            os.write(fd, hashlib.sha256(os.urandom(32)).hexdigest().encode() + b"\n")
        finally:
            os.close(fd)
    fd = os.open(str(path), os.O_RDONLY | os.O_NOFOLLOW)
    try:
        return os.read(fd, 256).strip()
    finally:
        os.close(fd)


def sign(secret: bytes, material: str) -> str:
    return hmac.new(secret, material.encode(), hashlib.sha256).hexdigest()


def mail_material(payload: dict) -> str:
    return "mail\n{from}\n{to}\n{body}".format(
        **{"from": payload.get("from", ""), "to": payload.get("to", ""), "body": payload.get("body", "")}
    )


def lock_material(payload: dict) -> str:
    return "lock\n{holder}\n{path}".format(
        holder=payload.get("holder", ""), path=payload.get("path", "")
    )


def stamp_mail(secret: bytes, payload: dict) -> dict:
    payload = dict(payload)
    payload["proof"] = sign(secret, mail_material(payload))
    return payload


def stamp_lock(secret: bytes, payload: dict) -> dict:
    payload = dict(payload)
    payload["proof"] = sign(secret, lock_material(payload))
    return payload


def proof_ok(secret: bytes, kind: str, payload: dict, me: str) -> bool:
    who = payload.get("from") if kind == "mail" else payload.get("holder")
    if who != me:
        return True
    material = mail_material(payload) if kind == "mail" else lock_material(payload)
    expected = sign(secret, material)
    given = payload.get("proof") or ""
    return hmac.compare_digest(str(given), expected)


def allowed_path(path: str) -> bool:
    parts = path.split("/")
    return (
        len(parts) == 3
        and parts[0] == "coordination"
        and parts[1] in ("mail", "locks")
        and SAFE_NAME.fullmatch(parts[2]) is not None
    )


def inside(root: Path, path: Path) -> bool:
    root_real = root.resolve()
    try:
        path_real = path.resolve()
    except OSError:
        return False
    try:
        return os.path.commonpath([path_real, root_real]) == str(root_real)
    except ValueError:
        return False


def assert_real_dir(root: Path, path: Path):
    path.mkdir(parents=True, exist_ok=True)
    if path.is_symlink() or not path.is_dir():
        raise SystemExit(f"ERROR: refusing symlink mailbox directory {path}")
    if not inside(root, path):
        raise SystemExit(f"ERROR: mailbox directory escapes the repo: {path}")
    current = path
    while current != root and current != current.parent:
        if current.is_symlink():
            raise SystemExit(f"ERROR: refusing symlink in mailbox path {current}")
        current = current.parent


def write_bytes(path: Path, data: bytes):
    if path.is_symlink():
        raise SystemExit(f"ERROR: refusing to write through symlink {path}")
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW
    fd = os.open(str(path), flags, 0o644)
    try:
        os.write(fd, data)
    finally:
        os.close(fd)


def write_rows(root: Path, directory: Path, rows: dict):
    assert_real_dir(root, directory)
    keep = set()
    for name, payload in rows.items():
        if not SAFE_NAME.fullmatch(name):
            continue
        keep.add(name)
        write_bytes(directory / name, (json.dumps(payload, indent=2) + "\n").encode())
    for item in directory.glob("*.json"):
        if item.is_symlink():
            raise SystemExit(f"ERROR: refusing symlink mailbox file {item}")
        if item.name not in keep:
            item.unlink()


def read_rows(directory: Path) -> dict:
    rows = {}
    if not directory.is_dir() or directory.is_symlink():
        return rows
    for item in directory.glob("*.json"):
        if item.is_symlink() or not SAFE_NAME.fullmatch(item.name):
            continue
        try:
            fd = os.open(str(item), os.O_RDONLY | os.O_NOFOLLOW)
            with os.fdopen(fd, "r", encoding="utf-8") as fh:
                rows[item.name] = json.load(fh)
        except (OSError, json.JSONDecodeError):
            continue
    return rows


def read_remote(root: Path, rev: str) -> dict:
    proc = git(root, "ls-tree", "-r", "-z", rev)
    found = {}
    for rec in proc.stdout.split(b"\0"):
        if not rec or b"\t" not in rec:
            continue
        meta, raw_path = rec.split(b"\t", 1)
        parts = meta.decode().split()
        if len(parts) != 3:
            continue
        mode, typ, sha = parts
        path = raw_path.decode("utf-8", "replace")
        if typ != "blob" or mode != "100644" or not allowed_path(path):
            continue
        blob = git(root, "cat-file", "blob", sha).stdout
        if len(blob) > MAX_BLOB:
            continue
        try:
            found[path] = json.loads(blob.decode())
        except (UnicodeDecodeError, json.JSONDecodeError):
            continue
    return found


def split_rows(tree: dict) -> tuple[dict, dict]:
    mail, locks = {}, {}
    for path, payload in tree.items():
        name = path.rsplit("/", 1)[-1]
        if "/mail/" in path:
            mail[name] = payload
        else:
            locks[name] = payload
    return mail, locks


def mktree(root: Path, lines: list[str]) -> str:
    data = "".join(lines).encode()
    return git(root, "mktree", input_bytes=data).stdout.decode().strip()


def blob(root: Path, data: bytes) -> str:
    return git(root, "hash-object", "-w", "--stdin", input_bytes=data).stdout.decode().strip()


def build_commit(root: Path, parent: str | None, mail: dict, locks: dict) -> str:
    def lines_for(rows: dict) -> list[str]:
        out = []
        for name, payload in sorted(rows.items()):
            if not SAFE_NAME.fullmatch(name):
                continue
            sha = blob(root, (json.dumps(payload, indent=2) + "\n").encode())
            out.append(f"100644 blob {sha}\t{name}\n")
        return out

    mail_tree = mktree(root, lines_for(mail))
    lock_tree = mktree(root, lines_for(locks))
    coord_tree = mktree(
        root,
        [
            f"040000 tree {mail_tree}\tmail\n",
            f"040000 tree {lock_tree}\tlocks\n",
        ],
    )
    root_tree = mktree(root, [f"040000 tree {coord_tree}\tcoordination\n"])
    args = ["commit-tree", root_tree, "-m", "Sync coordination mail and locks"]
    if parent:
        args[2:2] = ["-p", parent]
    return git(root, *args).stdout.decode().strip()


def tip(root: Path) -> str | None:
    proc = git(root, "rev-parse", "--verify", "--quiet", "refs/remotes/origin/coordination", check=False)
    if proc.returncode != 0:
        return None
    value = proc.stdout.decode().strip()
    return value or None


def fetch_remote(root: Path) -> bool:
    if git(root, "remote", "get-url", "origin", check=False).returncode != 0:
        return False
    proc = git(
        root,
        "fetch",
        "--quiet",
        "origin",
        "+coordination:refs/remotes/origin/coordination",
        check=False,
    )
    return proc.returncode == 0


def merge_locks(remote_rows, local_rows, me, secret):
    merged = {}
    for name, payload in remote_rows.items():
        if not proof_ok(secret, "lock", payload, me):
            raise SystemExit(f"ERROR: lock {payload.get('path') or name} claims to be {me} without this machine's proof")
        merged[name] = payload
    for name, payload in local_rows.items():
        if name not in merged:
            merged[name] = payload
            continue
        if merged[name].get("holder") != payload.get("holder"):
            path = payload.get("path") or name
            raise SystemExit(f"ERROR: {path} is locked by {merged[name].get('holder')}")
        merged[name] = payload
    for name, payload in list(remote_rows.items()):
        if name not in local_rows and payload.get("holder") == me and proof_ok(secret, "lock", payload, me):
            merged.pop(name, None)
    return merged


def filter_mail(rows: dict, me: str, secret: bytes) -> dict:
    kept = {}
    for name, payload in rows.items():
        if proof_ok(secret, "mail", payload, me):
            kept[name] = payload
        else:
            print(f"WARNING: dropped mail {name}; it claims to be {me} without this machine's proof", file=sys.stderr)
    return kept


def dirs(root: Path):
    mail = Path(os.environ.get("COORD_MAIL_DIR") or root / "coordination" / "mail")
    locks = Path(os.environ.get("COORD_LOCK_DIR") or root / "coordination" / "locks")
    return mail, locks


def publish_once(root: Path) -> int:
    mail_dir, lock_dir = dirs(root)
    fetched = fetch_remote(root)
    parent = tip(root) if fetched else None
    remote = read_remote(root, parent) if parent else {}
    remote_mail, remote_locks = split_rows(remote)
    secret = load_secret(root)
    me = holder()
    local_mail = filter_mail(read_rows(mail_dir), me, secret)
    local_locks = read_rows(lock_dir)
    merged_mail = filter_mail({**remote_mail, **local_mail}, me, secret)
    merged_locks = merge_locks(remote_locks, local_locks, me, secret)
    commit = build_commit(root, parent, merged_mail, merged_locks)
    write_rows(root, mail_dir, merged_mail)
    write_rows(root, lock_dir, merged_locks)
    if git(root, "remote", "get-url", "origin", check=False).returncode != 0:
        print("WARNING: no origin; coordination branch is local only", file=sys.stderr)
        git(root, "update-ref", "refs/heads/coordination", commit)
        return 0
    pushed = git(root, "push", "--quiet", "origin", f"{commit}:refs/heads/coordination", check=False)
    if pushed.returncode != 0:
        err = pushed.stderr.decode("utf-8", "replace").strip()
        print(f"WARNING: coordination push was rejected: {err}", file=sys.stderr)
        return 1
    git(root, "fetch", "--quiet", "origin", "+coordination:refs/remotes/origin/coordination")
    git(root, "update-ref", "refs/heads/coordination", "refs/remotes/origin/coordination", check=False)
    return 0


def push(root: Path) -> int:
    rc = publish_once(root)
    if rc == 0:
        return 0
    print("WARNING: retrying coordination sync against the remote tip", file=sys.stderr)
    return publish_once(root)


def pull(root: Path) -> int:
    mail_dir, lock_dir = dirs(root)
    if not fetch_remote(root):
        print("WARNING: coordination branch was not fetched; using the local mailbox", file=sys.stderr)
        return 0
    parent = tip(root)
    if not parent:
        return 0
    remote_mail, remote_locks = split_rows(read_remote(root, parent))
    secret = load_secret(root)
    me = holder()
    local_mail = filter_mail(read_rows(mail_dir), me, secret)
    local_locks = read_rows(lock_dir)
    local_mail.update(filter_mail(remote_mail, me, secret))
    for name, payload in list(local_locks.items()):
        if name not in remote_locks and payload.get("holder") != me:
            local_locks.pop(name, None)
    for name, payload in remote_locks.items():
        if not proof_ok(secret, "lock", payload, me):
            raise SystemExit(
                f"ERROR: lock {payload.get('path') or name} claims to be {me} without this machine's proof"
            )
        local_locks[name] = payload
    write_rows(root, mail_dir, local_mail)
    write_rows(root, lock_dir, local_locks)
    return 0


def write_mail(root: Path, frm: str, to: str, body: str) -> int:
    mail_dir, _ = dirs(root)
    assert_real_dir(root, mail_dir)
    digest = hashlib.sha256(f"{frm}\n{to}\n{body}".encode()).hexdigest()[:16]
    name = digest + ".json"
    payload = stamp_mail(load_secret(root), {"id": digest, "from": frm, "to": to, "body": body})
    dest = mail_dir / name
    if not dest.exists():
        write_bytes(dest, (json.dumps(payload, indent=2) + "\n").encode())
    print(digest)
    return 0


def write_lock(root: Path, path: str, who: str) -> int:
    _, lock_dir = dirs(root)
    assert_real_dir(root, lock_dir)
    name = hashlib.sha256(path.encode()).hexdigest()[:16] + ".json"
    dest = lock_dir / name
    if dest.exists() and not dest.is_symlink():
        current = json.loads(dest.read_text())
        if current.get("holder") != who:
            raise SystemExit(f"ERROR: {path} is locked by {current.get('holder')}")
    payload = stamp_lock(load_secret(root), {"path": path, "holder": who})
    write_bytes(dest, (json.dumps(payload, indent=2) + "\n").encode())
    print("locked", path)
    return 0


def remove_lock(root: Path, path: str, who: str) -> int:
    _, lock_dir = dirs(root)
    name = hashlib.sha256(path.encode()).hexdigest()[:16] + ".json"
    dest = lock_dir / name
    if not dest.exists():
        return 0
    if dest.is_symlink():
        raise SystemExit("ERROR: refusing to unlock through a symlink")
    current = json.loads(dest.read_text())
    if current.get("holder") != who:
        raise SystemExit(f"ERROR: {path} is locked by {current.get('holder')}")
    if not proof_ok(load_secret(root), "lock", current, who):
        raise SystemExit(f"ERROR: {path} is not this machine's lock")
    dest.unlink()
    print("unlocked", path)
    return 0


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        raise SystemExit("usage: coord_sync.py push|pull|write-mail|write-lock|remove-lock")
    root = Path(os.environ.get("COORD_ROOT") or Path(__file__).resolve().parents[1])
    cmd = argv[1]
    if cmd in ("push", "pull"):
        if not (root / ".git").exists() and git(root, "rev-parse", "--is-inside-work-tree", check=False).returncode != 0:
            print("WARNING: not a git checkout; skipping coordination sync", file=sys.stderr)
            return 0
        return push(root) if cmd == "push" else pull(root)
    if cmd == "write-mail" and len(argv) == 5:
        return write_mail(root, argv[2], argv[3], argv[4])
    if cmd == "write-lock" and len(argv) == 4:
        return write_lock(root, argv[2], argv[3])
    if cmd == "remove-lock" and len(argv) == 4:
        return remove_lock(root, argv[2], argv[3])
    raise SystemExit("usage: coord_sync.py push|pull|write-mail|write-lock|remove-lock")


if __name__ == "__main__":
    sys.exit(main(sys.argv))
