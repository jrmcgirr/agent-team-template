#!/usr/bin/env bash
# pre-push and the git wrapper's argument check.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
err=$(mktemp)
trap 'rm -f "$err"' EXIT

if scripts/git-guard.sh check-git push origin feature >/dev/null 2>"$err"; then
  :
else
  echo "ERROR: feature push blocked: $(cat "$err")"
  exit 1
fi
if scripts/git-guard.sh check-git push origin main >/dev/null 2>"$err"; then
  echo "ERROR: push to main was allowed"
  exit 1
fi
if scripts/git-guard.sh check-git push --force origin feature >/dev/null 2>"$err"; then
  echo "ERROR: force-push was allowed"
  exit 1
fi
if scripts/git-guard.sh check-git -c core.hooksPath=/tmp/nope status >/dev/null 2>"$err"; then
  echo "ERROR: hooksPath override was allowed"
  exit 1
fi

repo=$(mktemp -d)
git -C "$repo" init -q
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
echo one >"$repo/a"
git -C "$repo" add a
git -C "$repo" commit -q -m one
base=$(git -C "$repo" rev-parse HEAD)
echo two >"$repo/a"
git -C "$repo" commit -aq -m two
child=$(git -C "$repo" rev-parse HEAD)
zero=0000000000000000000000000000000000000000

cd "$repo"
if ! printf '%s %s %s %s\n' refs/heads/feature "$child" refs/heads/feature "$zero" | "$root/scripts/git-guard.sh" pre-push; then
  echo "ERROR: new branch was blocked"
  exit 1
fi
if printf '%s %s %s %s\n' refs/heads/main "$child" refs/heads/main "$base" | "$root/scripts/git-guard.sh" pre-push >/dev/null 2>"$err"; then
  echo "ERROR: push to main was allowed by pre-push"
  exit 1
fi
# child is not an ancestor of base, so updating feature from child back to base is a force-push.
if printf '%s %s %s %s\n' refs/heads/feature "$base" refs/heads/feature "$child" | "$root/scripts/git-guard.sh" pre-push >/dev/null 2>"$err"; then
  echo "ERROR: force-push was allowed by pre-push"
  exit 1
fi
echo "ok     git guard"
