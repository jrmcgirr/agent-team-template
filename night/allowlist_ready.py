#!/usr/bin/env python3
"""Exit 0 when a bdh ready JSON document contains an allowlisted bead id."""

from __future__ import annotations

import json
import sys


def allow_ids(path: str) -> set[str]:
    found: set[str] = set()
    for line in open(path, encoding="utf-8"):
        line = line.split("#", 1)[0].strip()
        if line:
            found.add(line)
    return found


def ready_ids(payload: object) -> set[str]:
    if isinstance(payload, dict):
        for key in ("issues", "beads", "items", "data"):
            if key in payload:
                return ready_ids(payload[key])
        if "id" in payload:
            return {str(payload["id"])}
        return set()
    if isinstance(payload, list):
        found: set[str] = set()
        for item in payload:
            found |= ready_ids(item)
        return found
    return set()


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("usage: allowlist_ready.py <allowlist> <ready.json>", file=sys.stderr)
        return 2
    allowed = allow_ids(argv[0])
    try:
        payload = json.loads(open(argv[1], encoding="utf-8").read() or "null")
    except json.JSONDecodeError:
        return 1
    if payload is None:
        return 1
    return 0 if ready_ids(payload) & allowed else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
