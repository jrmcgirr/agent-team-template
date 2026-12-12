#!/usr/bin/env bash
# Point this clone at hooks/ so push guards run for every agent and human.
# Does not change remotes and does not push.
set -euo pipefail
cd "$(dirname "$0")/.."
git rev-parse --show-toplevel >/dev/null
git config core.hooksPath hooks
chmod 755 hooks/* scripts/git-guard.sh scripts/command_guard.py scripts/protected-path.sh \
  scripts/hooks/* scripts/wrappers/* 2>/dev/null || true
echo "core.hooksPath=hooks"
echo "Agent command hooks in .claude, .codex, .cursor, and .gemini call scripts/command_guard.py."
echo "The night image additionally wraps git, gh, and bdh."
