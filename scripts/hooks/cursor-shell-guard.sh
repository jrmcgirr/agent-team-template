#!/usr/bin/env bash
# Cursor beforeShellExecution. Cursor treats a JSON permission of "deny" on
# stdout as the decision, so a blocked command exits 0 after printing that JSON.
# The shared guard still exits 2; this wrapper translates it.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
err=$(mktemp)
if python3 "$root/scripts/command_guard.py" >/dev/null 2>"$err"; then
  rm -f "$err"
  printf '%s\n' '{"permission":"allow"}'
  exit 0
fi
reason=$(sed -n 's/^command-guard: //p' "$err" | head -n 1)
rm -f "$err"
[ -n "$reason" ] || reason="blocked by the team command guard"
python3 -c 'import json,sys; print(json.dumps({"permission":"deny","user_message":sys.argv[1],"agent_message":sys.argv[1]}))' "$reason"
exit 0
