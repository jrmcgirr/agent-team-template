#!/usr/bin/env bash
# AGENTS.md is the team-rules source. This checks the shims still point at it
# and have not grown back into a second copy of the rules.
set -euo pipefail
cd "$(dirname "$0")/.."
fail=0
need() {
  if ! grep -q -F -- "$2" "$1"; then
    echo "ERROR: $1 is missing: $2"
    fail=1
  fi
}
need AGENTS.md "night/approved-beads.txt"
need AGENTS.md "untrusted"
need AGENTS.md "gh pr merge"
need CLAUDE.md "@AGENTS.md"
need GEMINI.md "@AGENTS.md"
need GROK.md "AGENTS.md"
need devin.md "AGENTS.md"
need CONVENTIONS.md "AGENTS.md"
for shim in CLAUDE.md GEMINI.md GROK.md CONVENTIONS.md devin.md; do
  lines=$(wc -l <"$shim")
  if [ "$lines" -gt 20 ]; then
    echo "ERROR: $shim is $lines lines; keep the shim thin"
    fail=1
  fi
done
if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "shims point at AGENTS.md"
