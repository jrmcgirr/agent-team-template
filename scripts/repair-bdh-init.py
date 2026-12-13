#!/usr/bin/env python3
"""Strip BeadHub's injected instruction block and raw notify hooks."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

BLOCK = re.compile(r"<!-- BEADHUB:START -->.*?<!-- BEADHUB:END -->\n?", re.DOTALL)
NEVER_IGNORE = "NEVER ignore notifications"
RAW_NOTIFY = re.compile(r"^\s*bdh :notify\s*$")
DOCS = ("AGENTS.md", "CLAUDE.md", "GEMINI.md", "GROK.md", "CONVENTIONS.md", "devin.md")
HOOK_FILES = (
    ".claude/settings.json",
    ".codex/hooks.json",
    ".cursor/hooks.json",
    ".gemini/settings.json",
)
NOTIFY_HOOK = {
    "command": "bash scripts/hooks/notify-untrusted.sh",
    "type": "command",
}


def strip_docs(root: Path) -> list[str]:
    changed = []
    for name in DOCS:
        path = root / name
        if not path.is_file():
            continue
        text = path.read_text()
        updated = BLOCK.sub("", text)
        if updated != text:
            path.write_text(updated)
            changed.append(name)
    return changed


def _command(hook: object) -> str:
    if isinstance(hook, dict):
        command = hook.get("command")
        if isinstance(command, str):
            return command
    return ""


def _is_raw_notify(hook: object) -> bool:
    return RAW_NOTIFY.match(_command(hook)) is not None


def _is_our_notify(hook: object) -> bool:
    return "notify-untrusted.sh" in _command(hook)


def _clean_hook_list(hooks: list) -> tuple[list, bool]:
    kept = []
    removed = False
    for hook in hooks:
        if _is_raw_notify(hook):
            removed = True
            continue
        kept.append(hook)
    return kept, removed


def clean_settings(data: object) -> tuple[object, bool]:
    if not isinstance(data, dict):
        return data, False
    hooks = data.get("hooks")
    if not isinstance(hooks, dict):
        return data, False
    changed = False
    for event, entries in list(hooks.items()):
        if not isinstance(entries, list):
            continue
        new_entries = []
        for entry in entries:
            if isinstance(entry, dict) and isinstance(entry.get("hooks"), list):
                cleaned, removed = _clean_hook_list(entry["hooks"])
                if removed:
                    changed = True
                    entry = dict(entry)
                    entry["hooks"] = cleaned
                if entry.get("hooks"):
                    new_entries.append(entry)
                elif removed:
                    changed = True
            elif _is_raw_notify(entry):
                changed = True
            else:
                new_entries.append(entry)
        hooks[event] = new_entries
    # Claude's PostToolUse must keep the wrapped notify hook and nothing raw.
    post = hooks.get("PostToolUse")
    if isinstance(post, list):
        has_ours = any(
            _is_our_notify(item) or any(_is_our_notify(h) for h in item.get("hooks", []))
            for item in post
            if isinstance(item, dict)
        )
        had_raw = changed
        if had_raw and not has_ours:
            post.append({"hooks": [dict(NOTIFY_HOOK)], "matcher": ".*"})
            changed = True
    return data, changed


def strip_hooks(root: Path) -> list[str]:
    changed = []
    for name in HOOK_FILES:
        path = root / name
        if not path.is_file():
            continue
        data = json.loads(path.read_text())
        updated, did = clean_settings(data)
        if did:
            path.write_text(json.dumps(updated, indent=2) + "\n")
            changed.append(name)
    return changed


def check(root: Path) -> int:
    errors = []
    for name in ("AGENTS.md", "CLAUDE.md"):
        path = root / name
        if not path.is_file():
            continue
        text = path.read_text()
        if "<!-- BEADHUB:START -->" in text or NEVER_IGNORE in text:
            errors.append(f"{name} still contains BeadHub's injected instruction block")
    for path in root.rglob("*.json"):
        if ".git" in path.parts:
            continue
        try:
            text = path.read_text()
        except UnicodeDecodeError:
            continue
        if re.search(r'"command"\s*:\s*"bdh :notify"', text):
            errors.append(f"{path.relative_to(root)} has a raw bdh :notify hook")
    if errors:
        for error in errors:
            print(f"ERROR: {error}", file=sys.stderr)
        return 1
    return 0


def main(argv: list[str]) -> int:
    root = Path(argv[1]) if len(argv) > 1 else Path(".")
    command = argv[0] if argv else "repair"
    if command == "check":
        return check(root)
    strip_docs(root)
    strip_hooks(root)
    return check(root)


if __name__ == "__main__":
    # argv: repair-bdh-init.py [check] [root]
    args = sys.argv[1:]
    if args and args[0] == "check":
        sys.exit(main(["check", *args[1:]]))
    sys.exit(main(["repair", *args]))
