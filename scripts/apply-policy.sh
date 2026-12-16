#!/usr/bin/env bash
# Push policy/roles/*.md and policy/invariants/*.md to the BeadHub project policy.
# Substitutes {{KEY}} placeholders from policy/team.env. Adds roles and invariants
# that don't exist yet and edits the ones that do.
#   scripts/apply-policy.sh [--dry-run]
#
# BeadHub has returned HTTP 500 "creating policy version" while still printing
# "Added role". A zero exit from that write is not enough: this script re-reads
# `bdh :policy` and exits non-zero unless the stored playbooks match the files.
set -euo pipefail
cd "$(dirname "$0")/.."

DRY=false
[ "${1:-}" = "--dry-run" ] && DRY=true

render() { # render <file>: substitute {{KEY}} from team.env
  python3 - "$1" <<'PY'
import pathlib, re, sys
env = dict(l.split("=", 1) for l in pathlib.Path("policy/team.env").read_text().split() if "=" in l)
text = pathlib.Path(sys.argv[1]).read_text()
def sub(m):
    if m.group(1) not in env: sys.exit(f"ERROR: {{{{{m.group(1)}}}}} not set in policy/team.env")
    return env[m.group(1)]
sys.stdout.write(re.sub(r"\{\{([A-Z_]+)\}\}", sub, text))
PY
}

bdh_json() {
  local err out
  err=$(mktemp)
  if ! out=$(bdh :policy --only-selected=false --json 2>"$err"); then
    echo "WARNING: policy/ in git remains the source of truth. BeadHub did not answer." >&2
    echo "ERROR: bdh :policy failed: $(cat "$err") $out" >&2
    rm -f "$err"
    exit 1
  fi
  if grep -qiE 'BeadHub error|creating policy version|HTTP/? ?500' "$err"; then
    echo "ERROR: BeadHub rejected bdh :policy: $(cat "$err")" >&2
    rm -f "$err"
    exit 1
  fi
  rm -f "$err"
  printf '%s' "$out"
}

bdh_write() {
  local out rc
  set +e
  out=$(bdh "$@" 2>&1)
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    echo "WARNING: policy/ in git remains the source of truth. BeadHub did not store this write." >&2
    echo "ERROR: bdh $* failed ($rc): $out" >&2
    exit 1
  fi
  if printf '%s\n' "$out" | grep -qiE 'BeadHub error|creating policy version|HTTP/? ?500'; then
    echo "WARNING: policy/ in git remains the source of truth. A BeadHub 500 is not a saved policy." >&2
    echo "ERROR: BeadHub rejected the policy write (known failure: HTTP 500 creating policy version): $out" >&2
    exit 1
  fi
}

current=$(bdh_json)
roles=$(jq -r '.policy.roles | keys[]' <<<"$current")

for f in policy/roles/*.md; do
  name=$(basename "$f" .md)
  body=$(render "$f")
  if grep -qx "$name" <<<"$roles"; then
    [ "$(jq -r --arg r "$name" '.policy.roles[$r].playbook_md' <<<"$current")" = "$body" ] && { echo "unchanged role $name"; continue; }
    echo "edit role $name"
    $DRY || bdh_write :policy edit --role "$name" --playbook - <<<"$body"
  else
    echo "add role $name"
    $DRY || bdh_write :policy add --role --name "$name" --playbook - <<<"$body"
  fi
done

for f in policy/invariants/*.md; do
  rendered=$(render "$f")
  title=$(head -1 <<<"$rendered" | sed 's/^# *//')
  guidance=$(tail -n +2 <<<"$rendered")
  id=$(jq -r --arg t "$title" '.policy.invariants[] | select(.title == $t) | .id' <<<"$current")
  if [ -n "$id" ]; then
    [ "$(jq -r --arg i "$id" '.policy.invariants[] | select(.id == $i) | .body_md' <<<"$current")" = "$guidance" ] && { echo "unchanged invariant $id"; continue; }
    echo "edit invariant $id ($title)"
    $DRY || bdh_write :policy edit --invariant "$id" --guidance - <<<"$guidance"
  else
    echo "add invariant: $title"
    $DRY || bdh_write :policy add --invariant --title "$title" --guidance - <<<"$guidance"
  fi
done

if $DRY; then
  exit 0
fi

current=$(bdh_json)
missing=0
for f in policy/roles/*.md; do
  name=$(basename "$f" .md)
  body=$(render "$f")
  stored=$(jq -r --arg r "$name" '.policy.roles[$r].playbook_md // empty' <<<"$current")
  if [ "$stored" != "$body" ]; then
    echo "WARNING: policy/ in git remains the source of truth. BeadHub did not store this write." >&2
    echo "ERROR: role $name was not stored. BeadHub's 'creating policy version' 500 can print Added role and still drop the write." >&2
    missing=1
  fi
done
for f in policy/invariants/*.md; do
  rendered=$(render "$f")
  title=$(head -1 <<<"$rendered" | sed 's/^# *//')
  guidance=$(tail -n +2 <<<"$rendered")
  stored=$(jq -r --arg t "$title" '.policy.invariants[] | select(.title == $t) | .body_md' <<<"$current")
  if [ "$stored" != "$guidance" ]; then
    echo "ERROR: invariant '$title' was not stored." >&2
    missing=1
  fi
done
[ "$missing" -eq 0 ]
echo
jq -r '"policy v\(.policy.version): roles \(.policy.roles | keys | join(", ")); \(.policy.invariants | length) invariants"' <<<"$current"
