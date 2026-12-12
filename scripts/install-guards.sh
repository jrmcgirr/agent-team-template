#!/usr/bin/env bash
# Point this clone at hooks/ so push guards run for every agent and human.
# Does not change remotes and does not push.
set -euo pipefail
cd "$(dirname "$0")/.."
git rev-parse --show-toplevel >/dev/null
git config core.hooksPath hooks
chmod 755 hooks/* scripts/git-guard.sh scripts/command_guard.py scripts/protected-path.sh \
  scripts/hooks/* scripts/wrappers/* 2>/dev/null || true

# bd init rewrites .beads/hooks and the upstream copies continue after a timeout.
# Re-apply fail-closed so a later `bd init` does not undo that.
if [ -d .beads/hooks ]; then
  python3 - <<'PY'
from pathlib import Path
for path in Path(".beads/hooks").iterdir():
    if not path.is_file():
        continue
    text = path.read_text()
    if "continuing without beads" not in text:
        continue
    lines = text.splitlines()
    out = []
    i = 0
    while i < len(lines):
        line = lines[i].replace("continuing without beads", "refusing to continue")
        out.append(line)
        if "refusing to continue" in line and i + 1 < len(lines) and lines[i + 1].strip() == "_bd_exit=0":
            out.append(lines[i + 1].replace("_bd_exit=0", "_bd_exit=1"))
            i += 2
            continue
        i += 1
    path.write_text("\n".join(out) + ("\n" if text.endswith("\n") else ""))
    print("fail-closed", path)
PY
fi
echo "core.hooksPath=hooks"
echo "Agent command hooks in .claude, .codex, .cursor, and .gemini call scripts/command_guard.py."
echo "The night image additionally wraps git, gh, and bdh."
