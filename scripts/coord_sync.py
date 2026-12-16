#!/usr/bin/env python3
"""Publish coordination/mail and coordination/locks on the git branch `coordination`.

Mail files are content-addressed and union-merged, so a sync does not drop a
message another lane already pushed. Locks are per path. This machine only
removes a remote lock when it is the holder and the local lock file is gone.
Push is not last-write-wins: a rejected push retries once against the new tip,
and a lock held by someone else fails the command.
"""
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path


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


def load_json_dir(path: Path):
    rows = {}
    if not path.is_dir():
        return rows
    for item in path.glob("*.json"):
        try:
            rows[item.name] = json.loads(item.read_text())
        except json.JSONDecodeError:
            continue
    return rows


def write_json(path: Path, rows):
    path.mkdir(parents=True, exist_ok=True)
    keep = set(rows)
    for item in path.glob("*.json"):
        if item.name not in keep:
            item.unlink()
    for name, payload in rows.items():
        dest = path / name
        dest.write_text(json.dumps(payload, indent=2) + "\n")


def lock_name(path: str) -> str:
    return hashlib.sha256(path.encode()).hexdigest()[:16] + ".json"


def holder():
    return os.environ.get("COORD_ALIAS") or os.environ.get("USER") or "agent"


def ensure_branch(root: Path):
    if git(root, "rev-parse", "--verify", "--quiet", "refs/heads/coordination", check=False).returncode == 0:
        return
    tree = git(root, "mktree", input_bytes=b"").stdout.decode().strip()
    commit = git(root, "commit-tree", tree, "-m", "coordination mailbox").stdout.decode().strip()
    git(root, "update-ref", "refs/heads/coordination", commit)


def worktree(root: Path) -> Path:
    git_dir = Path(git(root, "rev-parse", "--git-common-dir").stdout.decode().strip())
    if not git_dir.is_absolute():
        git_dir = (root / git_dir).resolve()
    wt = git_dir / "coord-wt"
    ensure_branch(root)
    if not (wt / "coordination").exists() and not (wt / ".git").exists():
        git(root, "worktree", "add", "--quiet", str(wt), "coordination")
    else:
        git(root, "-C", str(wt), "checkout", "--quiet", "coordination")
    return wt


def fetch_remote(root: Path):
    if git(root, "remote", "get-url", "origin", check=False).returncode != 0:
        return False
    proc = git(
        root,
        "fetch",
        "--quiet",
        "origin",
        "coordination:refs/remotes/origin/coordination",
        check=False,
    )
    return proc.returncode == 0


def reset_to_remote(root: Path, wt: Path):
    if git(root, "rev-parse", "--verify", "--quiet", "refs/remotes/origin/coordination", check=False).returncode != 0:
        return
    git(root, "-C", str(wt), "reset", "--hard", "--quiet", "origin/coordination")


def merge_locks(remote_rows, local_rows, me):
    merged = dict(remote_rows)
    for name, payload in local_rows.items():
        if name not in merged:
            merged[name] = payload
            continue
        if merged[name].get("holder") != payload.get("holder"):
            path = payload.get("path") or name
            raise SystemExit(
                f"ERROR: {path} is locked by {merged[name].get('holder')}"
            )
        merged[name] = payload
    for name, payload in list(remote_rows.items()):
        if name not in local_rows and payload.get("holder") == me:
            merged.pop(name, None)
    return merged


def publish_once(root: Path):
    mail_dir = Path(os.environ.get("COORD_MAIL_DIR") or root / "coordination" / "mail")
    lock_dir = Path(os.environ.get("COORD_LOCK_DIR") or root / "coordination" / "locks")
    fetched = fetch_remote(root)
    wt = worktree(root)
    if fetched:
        reset_to_remote(root, wt)
    remote_mail = load_json_dir(wt / "coordination" / "mail")
    remote_locks = load_json_dir(wt / "coordination" / "locks")
    local_mail = load_json_dir(mail_dir)
    local_locks = load_json_dir(lock_dir)
    merged_mail = dict(remote_mail)
    merged_mail.update(local_mail)
    merged_locks = merge_locks(remote_locks, local_locks, holder())
    write_json(wt / "coordination" / "mail", merged_mail)
    write_json(wt / "coordination" / "locks", merged_locks)
    git(root, "-C", str(wt), "add", "--", "coordination")
    dirty = git(root, "-C", str(wt), "diff", "--cached", "--quiet", check=False).returncode != 0
    if dirty:
        git(root, "-C", str(wt), "commit", "--quiet", "-m", "Sync coordination mail and locks")
    write_json(mail_dir, merged_mail)
    # Keep an unpublished lock this machine holds if the commit did not include a conflict.
    write_json(lock_dir, merged_locks)
    if git(root, "remote", "get-url", "origin", check=False).returncode != 0:
        print("WARNING: no origin; coordination branch is local only", file=sys.stderr)
        return 0
    pushed = git(root, "-C", str(wt), "push", "--quiet", "origin", "coordination", check=False)
    if pushed.returncode != 0:
        err = pushed.stderr.decode("utf-8", "replace").strip()
        print(f"WARNING: coordination push was rejected: {err}", file=sys.stderr)
        return 1
    git(root, "fetch", "--quiet", "origin", "coordination:refs/remotes/origin/coordination")
    git(root, "update-ref", "refs/heads/coordination", "refs/remotes/origin/coordination", check=False)
    return 0


def push(root: Path):
    rc = publish_once(root)
    if rc == 0:
        return 0
    print("WARNING: retrying coordination sync against the remote tip", file=sys.stderr)
    return publish_once(root)


def pull(root: Path):
    mail_dir = Path(os.environ.get("COORD_MAIL_DIR") or root / "coordination" / "mail")
    lock_dir = Path(os.environ.get("COORD_LOCK_DIR") or root / "coordination" / "locks")
    if not fetch_remote(root):
        print("WARNING: coordination branch was not fetched; using the local mailbox", file=sys.stderr)
        return 0
    wt = worktree(root)
    reset_to_remote(root, wt)
    remote_mail = load_json_dir(wt / "coordination" / "mail")
    remote_locks = load_json_dir(wt / "coordination" / "locks")
    local_mail = load_json_dir(mail_dir)
    local_locks = load_json_dir(lock_dir)
    local_mail.update(remote_mail)
    me = holder()
    for name, payload in list(local_locks.items()):
        if name not in remote_locks and payload.get("holder") != me:
            local_locks.pop(name, None)
    for name, payload in remote_locks.items():
        local_locks[name] = payload
    write_json(mail_dir, local_mail)
    write_json(lock_dir, local_locks)
    return 0


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("push", "pull"):
        raise SystemExit("usage: coord_sync.py push|pull")
    root = Path(os.environ.get("COORD_ROOT") or Path(__file__).resolve().parents[1])
    if not (root / ".git").exists() and git(root, "rev-parse", "--is-inside-work-tree", check=False).returncode != 0:
        print("WARNING: not a git checkout; skipping coordination sync", file=sys.stderr)
        return 0
    if sys.argv[1] == "push":
        return push(root)
    return pull(root)


if __name__ == "__main__":
    sys.exit(main())
