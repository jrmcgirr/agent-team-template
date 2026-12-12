#!/usr/bin/env bash
# The night bdh wrapper refuses night-ok and claims outside the baked allowlist.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/bdh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >"$BDH_LOG"
exit 0
EOF
chmod 755 "$tmp/bdh"
printf '%s\n' "bead-allowed" >"$tmp/allow"

run() {
  BDH_LOG=$tmp/log BDH_REAL=$tmp/bdh NIGHT_ALLOWLIST=$tmp/allow \
    bash scripts/wrappers/bdh "$@" >"$tmp/out" 2>"$tmp/err"
}

if run label add bead-allowed night-ok; then
  echo "ERROR: night-ok label was accepted"
  exit 1
fi
grep -q 'refusing to add night-ok' "$tmp/err"

if run update bead-other --claim; then
  echo "ERROR: claim of a bead outside the allowlist was accepted"
  exit 1
fi
grep -q 'not on the night allowlist' "$tmp/err"

run update bead-allowed --claim
grep -qx 'update bead-allowed --claim' "$tmp/log"
echo "ok     bdh wrapper"
