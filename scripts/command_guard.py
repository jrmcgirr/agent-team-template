#!/usr/bin/env python3
"""Deny agent shell commands that push to main, force-push, or merge as a human.

stdin is either a JSON tool call or, with --text, a raw command.
Exit 0 allows the command. Exit 2 denies it.
stdout is a JSON decision so Claude, Cursor, Codex, and Gemini hooks can all read it.
stderr is the one-line reason on deny.

GIT_GUARD_MODE=night allows `gh pr merge` text through this check. The night gh
wrapper and the egress proxy still refuse merges into main and merges that touch
protected paths. Day mode (the default) refuses every `gh pr merge`.
"""

from __future__ import annotations

import json
import os
import re
import shlex
import sys

DENY_EXIT = 2


def _command_from_payload(payload: object) -> str | None:
    if isinstance(payload, str):
        return payload
    if not isinstance(payload, dict):
        return None
    tool_input = payload.get("tool_input")
    if isinstance(tool_input, dict):
        for key in ("command", "cmd", "cmd_line"):
            value = tool_input.get(key)
            if isinstance(value, str):
                return value
    for key in ("command", "cmd"):
        value = payload.get(key)
        if isinstance(value, str):
            return value
    return None


def _tokens(command: str) -> list[str] | None:
    try:
        return shlex.split(command)
    except ValueError:
        return None


def _git_subcommand(tokens: list[str]) -> str | None:
    if "git" not in tokens:
        return None
    index = tokens.index("git") + 1
    valued = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env"}
    take_value = False
    while index < len(tokens):
        token = tokens[index]
        if take_value:
            take_value = False
            index += 1
            continue
        if token in valued:
            take_value = True
            index += 1
            continue
        if token.startswith("-"):
            index += 1
            continue
        return token
    return None


def _dest_is_protected(token: str) -> bool:
    dest = token.split(":", 1)[1] if ":" in token else token
    return dest in {"main", "night", "refs/heads/main", "refs/heads/night"} or token in {
        "main",
        "night",
        "refs/heads/main",
        "refs/heads/night",
    }


def decide(command: str) -> str | None:
    """Return a deny reason, or None when the command may run."""
    mode = os.environ.get("GIT_GUARD_MODE", "day")
    raw = command.strip()
    if not raw:
        return None
    lowered = raw.lower()
    if "git" in lowered and ("hookspath" in lowered or "--no-verify" in lowered):
        return "refusing to disable git hooks"
    tokens = _tokens(raw)
    if tokens is None:
        if re.search(r"\bgit\b", lowered) and re.search(r"\bpush\b", lowered):
            return "refusing unparseable git push"
        if "gh" in lowered and "pr" in lowered and "merge" in lowered and mode != "night":
            return "agents may not run gh pr merge"
        return "refusing unparseable shell command"

    if _git_subcommand(tokens) == "push":
        for token in tokens:
            if token in {"--force", "--force-with-lease", "--force-if-includes", "--mirror", "--all", "--delete"}:
                return f"refusing git push {token}"
            if token.startswith("--force"):
                return "refusing force-push"
            if token.startswith("-") and not token.startswith("--") and "f" in token[1:]:
                return f"refusing force-push flag {token}"
            if token == "--no-verify" or token.startswith("--no-verify="):
                return "refusing --no-verify"
            bare = token[1:] if token.startswith("+") else token
            if not bare.startswith("-") and _dest_is_protected(bare):
                return f"refusing to push {bare}"
        if any(token == "-c" or token.startswith("-c") and "hookspath" in token.lower() for token in tokens):
            return "refusing to override core.hooksPath"

    if "gh" in tokens and "pr" in tokens and "merge" in tokens and mode != "night":
        return "agents may not run gh pr merge; a human merges"
    if "gh" in tokens and "pr" in tokens and "review" in tokens:
        if any(token in {"--approve", "-a", "approve", "APPROVE"} for token in tokens):
            return "agents may not approve pull requests"
    if "gh" in tokens and "api" in tokens:
        blob = " ".join(tokens)
        if re.search(r"pulls/.*/merge", blob) or blob.endswith("/merge"):
            return "agents may not call the pull-request merge API"
        if "APPROVE" in blob or "--approve" in tokens:
            return "agents may not approve pull requests"
    if "bdh" in tokens and "label" in tokens and "add" in tokens and "night-ok" in tokens:
        return "night-ok is a human gate; add the bead id to night/approved-beads.txt in a reviewed PR"
    for index, token in enumerate(tokens):
        if "hookspath" in token.lower():
            return "refusing to override core.hooksPath"
        if token == "-c" and index + 1 < len(tokens) and "hookspath" in tokens[index + 1].lower():
            return "refusing to override core.hooksPath"
    return None


def emit(reason: str | None) -> int:
    decision = "deny" if reason else "allow"
    message = reason or ""
    body = {
        "decision": decision,
        "permission": decision,
        "reason": message,
        "user_message": message,
        "agent_message": message,
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": decision,
            "permissionDecisionReason": message,
        },
    }
    json.dump(body, sys.stdout)
    sys.stdout.write("\n")
    if reason:
        print(f"command-guard: {reason}", file=sys.stderr)
        return DENY_EXIT
    return 0


def main(argv: list[str]) -> int:
    if argv and argv[0] == "--text":
        command = " ".join(argv[1:])
    else:
        raw = sys.stdin.read()
        if not raw.strip():
            return emit(None)
        try:
            payload = json.loads(raw)
        except json.JSONDecodeError:
            payload = raw
        command = _command_from_payload(payload)
        if command is None:
            return emit(None)
    return emit(decide(command))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
