#!/usr/bin/env bash
# A BeadHub write that prints Added role and does not persist must fail the script.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/bdh" <<'EOF'
#!/bin/sh
if [ "$2" = "--only-selected=false" ]; then
  printf '%s\n' '{"policy":{"roles":{},"invariants":[]}}'
  exit 0
fi
printf '%s\n' "Added role"
exit 0
EOF
chmod 755 "$tmp/bdh"
set +e
PATH="$tmp:$PATH" bash scripts/apply-policy.sh >"$tmp/out" 2>"$tmp/err"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  echo "ERROR: apply-policy succeeded even though roles were not stored"
  exit 1
fi
grep -q 'was not stored' "$tmp/err"

cat >"$tmp/bdh" <<'EOF'
#!/bin/sh
if [ "$2" = "--only-selected=false" ]; then
  printf '%s\n' '{"policy":{"roles":{},"invariants":[]}}'
  exit 0
fi
printf '%s\n' "Added role"
printf '%s\n' "BeadHub error (500): creating policy version"
exit 0
EOF
chmod 755 "$tmp/bdh"
set +e
PATH="$tmp:$PATH" bash scripts/apply-policy.sh >"$tmp/out" 2>"$tmp/err"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  echo "ERROR: apply-policy succeeded on a BeadHub 500"
  exit 1
fi
grep -q 'creating policy version' "$tmp/err"
echo "ok     apply-policy fails closed"
