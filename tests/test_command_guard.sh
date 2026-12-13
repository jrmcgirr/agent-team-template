#!/usr/bin/env bash
# The agent command guard blocks pushes to main, force-pushes, merges, and night-ok.
set -euo pipefail
cd "$(dirname "$0")/.."
guard=(python3 scripts/command_guard.py --text)

deny() {
  if "${guard[@]}" "$1" >/dev/null 2>"$err"; then
    echo "ERROR: allowed: $1"
    exit 1
  fi
}
allow() {
  if ! "${guard[@]}" "$1" >/dev/null 2>"$err"; then
    echo "ERROR: blocked: $1 ($(cat "$err"))"
    exit 1
  fi
}

err=$(mktemp)
trap 'rm -f "$err"' EXIT

deny "git push origin main"
deny "git push origin HEAD:main"
deny "git push --force origin feature"
deny "git push -uf origin feature"
deny "git push --no-verify origin feature"
deny "gh pr merge 12"
deny "gh pr review 12 --approve"
deny "bdh label add bead-1 night-ok"
allow "git push -u origin feature"
allow "git commit -m 'please do not push main'"
allow "make test"

GIT_GUARD_MODE=night allow "gh pr merge 12"
if GIT_GUARD_MODE=night "${guard[@]}" "git push origin main" >/dev/null 2>"$err"; then
  echo "ERROR: night mode allowed a push to main"
  exit 1
fi

# JSON tool-call shape used by Claude hooks.
if printf '%s' '{"tool_input":{"command":"git push origin main"}}' | python3 scripts/command_guard.py >/dev/null 2>"$err"; then
  echo "ERROR: JSON push to main was allowed"
  exit 1
fi
echo "ok     command guard"
