#!/usr/bin/env bash
# Starter backlog is valid (8 beads) without bd. apply-policy --dry-run is clean
# against a stub BeadHub that has no roles yet.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(python3 scripts/beads-from-json.py kickoff/starter-backlog.json)
count=$(python3 -c 'import json; print(len(json.load(open("kickoff/starter-backlog.json"))["beads"]))')
[ "$count" -eq 8 ]
printf '%s\n' "$out" | grep -q 'Dry run only'
printf '%s\n' "$out" | grep -q '8 beads' || printf '%s\n' "$out" | grep -q 'night-test'

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/bdh" <<'EOF'
#!/bin/sh
if [ "$1" = ":policy" ]; then
  printf '%s\n' '{"policy":{"roles":{},"invariants":[]}}'
  exit 0
fi
echo "ERROR: dry-run invoked bdh $*" >&2
exit 1
EOF
chmod 755 "$tmp/bdh"
PATH="$tmp:$PATH" bash scripts/apply-policy.sh --dry-run >"$tmp/policy.out"
grep -q 'add role developer' "$tmp/policy.out"
grep -q 'add role tester' "$tmp/policy.out"
if grep -q 'ERROR' "$tmp/policy.out"; then
  echo "ERROR: apply-policy dry-run reported an error"
  exit 1
fi
echo "ok     policy and backlog"
