#!/usr/bin/env python3
"""Keep Beads' sync.remote free of embedded GitHub credentials.

bd init copies origin into .beads/config.yaml. If origin is
https://user:token@github.com/owner/repo.git, that token would be committed.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

CREDENTIAL_URL = re.compile(r"https?://[^/\s:@]+:[^/\s@]+@")
GITHUB_REMOTE = re.compile(
    r"^(\s*remote:\s*)(?:[\"']?)(?:git\+)?https://[^\s\"']+[\"']?\s*$",
    re.MULTILINE,
)


def repo_from_origin(url: str) -> str:
    cleaned = re.sub(r"^(?:git\+)?https://[^@/]+@", "https://", url.strip())
    cleaned = re.sub(r"^git\+", "", cleaned)
    cleaned = re.sub(r"\.git$", "", cleaned)
    for prefix in (
        "git@github.com:",
        "ssh://git@github.com/",
        "https://github.com/",
        "http://github.com/",
    ):
        if cleaned.startswith(prefix):
            cleaned = cleaned[len(prefix) :]
            break
    else:
        raise SystemExit(f"ERROR: origin is not a GitHub repo URL: {url}")
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", cleaned):
        raise SystemExit(f"ERROR: origin is not a GitHub repo URL: {url}")
    return cleaned


def credential_free_remote(repo: str, keep_git_plus: bool) -> str:
    base = f"https://github.com/{repo}.git"
    return f"git+{base}" if keep_git_plus else base


def rewrite(text: str, repo: str) -> str:
    def repl(match: re.Match[str]) -> str:
        raw = match.group(0)
        keep = "git+" in raw
        value = credential_free_remote(repo, keep)
        return f'{match.group(1)}"{value}"'

    updated, n = GITHUB_REMOTE.subn(repl, text, count=1)
    if n == 0 and "remote:" in text and CREDENTIAL_URL.search(text):
        raise SystemExit("ERROR: .beads/config.yaml has a credentialed URL that was not a GitHub remote")
    return updated


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(
            "usage: normalize-beads-remote.py repo-from-origin <url> | rewrite <file> <owner/repo> | check <file>",
            file=sys.stderr,
        )
        return 2
    cmd = argv[1]
    if cmd == "repo-from-origin" and len(argv) == 3:
        print(repo_from_origin(argv[2]))
        return 0
    if cmd == "check" and len(argv) == 3:
        text = Path(argv[2]).read_text()
        if CREDENTIAL_URL.search(text):
            print(f"ERROR: credential embedded in {argv[2]}", file=sys.stderr)
            return 1
        return 0
    if cmd == "rewrite" and len(argv) == 4:
        path = Path(argv[2])
        text = path.read_text()
        path.write_text(rewrite(text, argv[3]))
        return 0
    print("usage: normalize-beads-remote.py repo-from-origin|rewrite|check ...", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
