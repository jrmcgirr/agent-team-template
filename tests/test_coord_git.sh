#!/usr/bin/env bash
# Git-only coordination: a BeadHub 500 falls back to bd, a strict mode does not,
# a lost claim push releases the bead, and mail/locks survive a second clone.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/work"
export PATH="$tmp/bin:$PATH"
export BDH_LOG=$tmp/bdh.log
export BD_LOG=$tmp/bd.log
export COORD_ROOT=$tmp/work
export COORD_NO_SYNC=1
: >"$BDH_LOG"
: >"$BD_LOG"

cat >"$tmp/bin/bdh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$BDH_LOG"
if [ -n "${BDH_KEY_ECHO:-}" ]; then
  printf '%s\n' "$BEADHUB_API_KEY"
fi
printf '%s\n' "BeadHub error (500): creating policy version"
exit 1
EOF
cat >"$tmp/bin/bd" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$BD_LOG"
if [ "$1" = "ready" ]; then
  printf '%s\n' '[{"id":"bead-1"}]'
fi
if [ "$1" = "dolt" ] && [ "$2" = "push" ] && [ -n "${BD_PUSH_FAIL:-}" ]; then
  exit 1
fi
exit 0
EOF
chmod 755 "$tmp/bin/bdh" "$tmp/bin/bd"

BEADHUB_API_KEY=local-test-secret BDH_KEY_ECHO=1 COORD=auto \
  bash scripts/coord.sh ready --json >"$tmp/out" 2>"$tmp/err"
grep -q 'bead-1' "$tmp/out"
grep -q 'WARNING: BeadHub unavailable' "$tmp/err"
grep -q 'ready --json' "$BDH_LOG"
grep -q 'ready --json' "$BD_LOG"
if grep -q 'local-test-secret' "$tmp/err" "$tmp/out"; then
  echo "ERROR: coord printed a secret"
  exit 1
fi

: >"$BDH_LOG"
: >"$BD_LOG"
COORD=git bash scripts/coord.sh ready --json >"$tmp/out"
grep -q 'bead-1' "$tmp/out"
if [ -s "$BDH_LOG" ]; then
  echo "ERROR: COORD=git called bdh"
  exit 1
fi

: >"$BD_LOG"
COORD=git bash scripts/coord.sh claim bead-9 >"$tmp/claim.out" 2>"$tmp/claim.err"
grep -q 'dolt pull' "$BD_LOG"
grep -q 'update bead-9 --claim' "$BD_LOG"
grep -q 'dolt push' "$BD_LOG"

: >"$BD_LOG"
set +e
BD_PUSH_FAIL=1 COORD=git bash scripts/coord.sh claim bead-8 >"$tmp/fail.out" 2>"$tmp/fail.err"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  echo "ERROR: claim reported success when dolt push failed"
  exit 1
fi
grep -q 'unclaim bead-8' "$BD_LOG"
grep -q 'WARNING: bd dolt push failed after claim' "$tmp/fail.err"

: >"$BD_LOG"
set +e
COORD=beadhub bash scripts/coord.sh ready --json >"$tmp/strict.out" 2>"$tmp/strict.err"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  echo "ERROR: COORD=beadhub accepted a BeadHub 500"
  exit 1
fi
if [ -s "$BD_LOG" ]; then
  echo "ERROR: COORD=beadhub fell back to bd"
  exit 1
fi
grep -q 'forbids a silent fallback' "$tmp/strict.err"

mkdir -p "$tmp/work/coordination/mail" "$tmp/work/coordination/locks"
id1=$(COORD=git COORD_ALIAS=alice bash scripts/coord.sh mail-send bob 'hello once')
id2=$(COORD=git COORD_ALIAS=alice bash scripts/coord.sh mail-send bob 'hello once')
if [ "$id1" != "$id2" ]; then
  echo "ERROR: the same mail got two ids"
  exit 1
fi
count=$(find "$tmp/work/coordination/mail" -name '*.json' | wc -l)
if [ "$count" -ne 1 ]; then
  echo "ERROR: mail send duplicated the file"
  exit 1
fi

COORD=git COORD_ALIAS=alice bash scripts/coord.sh lock src/api.py >/dev/null
set +e
COORD=git COORD_ALIAS=bob bash scripts/coord.sh lock src/api.py >"$tmp/lock.out" 2>"$tmp/lock.err"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  echo "ERROR: second lane took a lock the first lane holds"
  exit 1
fi
grep -q 'locked by alice' "$tmp/lock.err"

# Two clones share mail and locks through the coordination branch.
bare=$tmp/remote.git
git init -q --bare "$bare"
for side in a b; do
  git init -q "$tmp/$side"
  git -C "$tmp/$side" config user.email test@example.com
  git -C "$tmp/$side" config user.name test
  echo start >"$tmp/$side/README.md"
  git -C "$tmp/$side" add README.md
  git -C "$tmp/$side" commit -q -m start
  git -C "$tmp/$side" remote add origin "$bare"
  if [ "$side" = "a" ]; then
    git -C "$tmp/$side" push -q origin HEAD:main
  else
    git -C "$tmp/$side" fetch -q origin main
  fi
done
unset COORD_NO_SYNC
COORD_ROOT=$tmp/a COORD_ALIAS=alice COORD=git \
  bash scripts/coord.sh mail-send bob 'from-a' >"$tmp/mail.id"
COORD_ROOT=$tmp/b COORD_ALIAS=bob COORD=git \
  bash scripts/coord.sh sync pull >"$tmp/pull.out" 2>"$tmp/pull.err"
listed=$(COORD_ROOT=$tmp/b COORD_ALIAS=bob COORD=git bash scripts/coord.sh mail-list bob)
if ! printf '%s\n' "$listed" | grep -q 'from-a'; then
  echo "ERROR: second clone did not see git mail"
  cat "$tmp/pull.err" >&2
  exit 1
fi
COORD_ROOT=$tmp/a COORD_ALIAS=alice COORD=git \
  bash scripts/coord.sh lock src/shared.py >/dev/null
set +e
COORD_ROOT=$tmp/b COORD_ALIAS=bob COORD=git \
  bash scripts/coord.sh lock src/shared.py >"$tmp/race.out" 2>"$tmp/race.err"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  echo "ERROR: lock push let the second lane hold a published lock"
  exit 1
fi
grep -q 'locked by alice' "$tmp/race.err"
echo "ok     coord git fallback"
