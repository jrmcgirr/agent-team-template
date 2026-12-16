#!/usr/bin/env bash
# Claim, sync, mail, and locks. Beads in git is enough. BeadHub is optional.
#   scripts/coord.sh ready [--json]
#   scripts/coord.sh claim <id>
#   scripts/coord.sh unclaim <id>
#   scripts/coord.sh close <id>
#   scripts/coord.sh pull|push
#   scripts/coord.sh mail-send <to> <message>
#   scripts/coord.sh mail-list [alias]
#   scripts/coord.sh lock <path>
#   scripts/coord.sh unlock <path>
#   scripts/coord.sh sync pull|push
set -euo pipefail
bin=$(cd "$(dirname "$0")" && pwd)
root=${COORD_ROOT:-$(cd "$bin/.." && pwd)}
cd "$root"

coord_file=${COORD_FILE:-$root/.agent-team/coord.local.env}
if [ -f "$coord_file" ]; then
  set -a
  # shellcheck disable=SC1090
  source "$coord_file"
  set +a
fi
COORD=${COORD:-auto}
case "$COORD" in
  auto|git|beadhub) ;;
  *) echo "ERROR: COORD must be auto, git, or beadhub, not '$COORD'" >&2; exit 1 ;;
esac

mail_dir=${COORD_MAIL_DIR:-$root/coordination/mail}
lock_dir=${COORD_LOCK_DIR:-$root/coordination/locks}
mkdir -p "$mail_dir" "$lock_dir"
export COORD_MAIL_DIR=$mail_dir COORD_LOCK_DIR=$lock_dir COORD_ROOT=$root

warn_git() {
  echo "WARNING: BeadHub unavailable; using git-only bd. Set COORD=git on every machine while BeadHub is down so claims are not split across two stores. Git-only claims are pull, then claim, then push. Two lanes can claim before either push; if push fails, this lane releases the bead." >&2
}

scrub() {
  python3 -c '
import os, sys
s = sys.stdin.read()
keys = ("BEADHUB_API_KEY", "GEMINI_API_KEY", "ANTHROPIC_API_KEY", "OPENAI_API_KEY", "XAI_API_KEY", "GH_TOKEN", "GOOGLE_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN")
for k in keys:
    v = os.environ.get(k) or ""
    if len(v) >= 6:
        s = s.replace(v, "***redacted***")
sys.stdout.write(s)
'
}

bdh_ok() {
  local out rc
  set +e
  out=$(bdh "$@" 2>&1)
  rc=$?
  set -e
  out=$(printf '%s\n' "$out" | scrub)
  if [ "$rc" -ne 0 ] || printf '%s\n' "$out" | grep -qiE 'BeadHub error|creating policy version|HTTP/? ?500|\b403\b'; then
    if [ "$COORD" = "beadhub" ]; then
      echo "ERROR: BeadHub failed and COORD=beadhub forbids a silent fallback." >&2
      printf '%s\n' "$out" >&2
      exit 1
    fi
    warn_git
    printf '%s\n' "$out" >&2
    return 1
  fi
  printf '%s\n' "$out"
}

use_bdh() {
  [ "$COORD" != "git" ] || return 1
  if ! command -v bdh >/dev/null 2>&1; then
    if [ "$COORD" = "beadhub" ]; then
      echo "ERROR: COORD=beadhub but bdh is not installed" >&2
      exit 1
    fi
    warn_git
    return 1
  fi
  return 0
}

sync_wanted() {
  [ "${COORD_NO_SYNC:-}" != "1" ] || return 1
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 1
  git remote get-url origin >/dev/null 2>&1 || return 1
  return 0
}

cmd=${1:-}
shift || true
case "$cmd" in
  ready)
    if use_bdh && bdh_ok ready "$@"; then
      exit 0
    fi
    bd ready "$@"
    ;;
  claim)
    id=${1:?usage: coord.sh claim <id>}
    if use_bdh && bdh_ok update "$id" --claim; then
      if ! bdh_ok dolt push >/dev/null; then
        echo "WARNING: BeadHub accepted the claim but did not push it." >&2
        exit 1
      fi
      exit 0
    fi
    bd dolt pull >/dev/null 2>&1 || echo "WARNING: bd dolt pull failed; claiming against the local database" >&2
    bd update "$id" --claim
    if ! bd dolt push >/dev/null 2>&1; then
      echo "WARNING: bd dolt push failed after claim. Another lane may have claimed $id. Releasing the local claim." >&2
      bd unclaim "$id" >/dev/null 2>&1 || true
      exit 1
    fi
    ;;
  unclaim)
    id=${1:?usage: coord.sh unclaim <id>}
    if use_bdh && bdh_ok unclaim "$id"; then exit 0; fi
    bd unclaim "$id"
    bd dolt push >/dev/null 2>&1 || echo "WARNING: bd dolt push failed after unclaim" >&2
    ;;
  close)
    id=${1:?usage: coord.sh close <id>}
    if use_bdh && bdh_ok close "$id"; then
      if ! bdh_ok dolt push >/dev/null; then
        echo "WARNING: BeadHub close was not pushed." >&2
        exit 1
      fi
      exit 0
    fi
    bd close "$id"
    bd dolt push >/dev/null 2>&1 || echo "WARNING: bd dolt push failed after close" >&2
    ;;
  pull)
    if use_bdh && bdh_ok dolt pull; then exit 0; fi
    bd dolt pull
    ;;
  push)
    if use_bdh && bdh_ok dolt push; then exit 0; fi
    bd dolt push
    ;;
  mail-send)
    to=${1:?usage: coord.sh mail-send <to> <message>}
    body=${2:?}
    from=${COORD_ALIAS:-${USER:-agent}}
    if [ "$COORD" != "git" ] && use_bdh && bdh_ok :aweb mail send "$to" "$body"; then
      exit 0
    fi
    python3 - "$mail_dir" "$from" "$to" "$body" <<'PY'
import hashlib, json, pathlib, sys
mail_dir, frm, to, body = sys.argv[1:]
digest = hashlib.sha256(f"{frm}\n{to}\n{body}".encode()).hexdigest()[:16]
path = pathlib.Path(mail_dir) / f"{digest}.json"
if not path.exists():
    path.write_text(json.dumps({"id": digest, "from": frm, "to": to, "body": body}, indent=2) + "\n")
print(digest)
PY
    if sync_wanted; then
      if ! python3 "$bin/coord_sync.py" push; then
        echo "WARNING: mail is on this machine only until scripts/coord.sh sync push succeeds." >&2
        exit 1
      fi
    fi
    ;;
  mail-list)
    alias=${1:-${COORD_ALIAS:-${USER:-agent}}}
    python3 - "$mail_dir" "$alias" <<'PY'
import json, pathlib, sys
mail_dir, alias = sys.argv[1:]
rows = []
for path in sorted(pathlib.Path(mail_dir).glob("*.json")):
    try:
        item = json.loads(path.read_text())
    except json.JSONDecodeError:
        continue
    if item.get("to") == alias:
        rows.append(item)
print(json.dumps(rows))
PY
    ;;
  lock)
    path=${1:?usage: coord.sh lock <path>}
    holder=${COORD_ALIAS:-${USER:-agent}}
    if [ "$COORD" != "git" ] && use_bdh && bdh_ok :aweb lock "$path"; then
      exit 0
    fi
    python3 - "$lock_dir" "$path" "$holder" <<'PY'
import hashlib, json, pathlib, sys
lock_dir, path, holder = sys.argv[1:]
name = hashlib.sha256(path.encode()).hexdigest()[:16] + ".json"
dest = pathlib.Path(lock_dir) / name
if dest.exists():
    cur = json.loads(dest.read_text())
    if cur.get("holder") != holder:
        sys.exit(f"ERROR: {path} is locked by {cur.get('holder')}")
dest.write_text(json.dumps({"path": path, "holder": holder}, indent=2) + "\n")
print("locked", path)
PY
    if sync_wanted; then
      if ! python3 "$bin/coord_sync.py" push; then
        python3 - "$lock_dir" "$path" "$holder" <<'PY'
import hashlib, json, pathlib, sys
lock_dir, path, holder = sys.argv[1:]
dest = pathlib.Path(lock_dir) / (hashlib.sha256(path.encode()).hexdigest()[:16] + ".json")
if dest.exists():
    cur = json.loads(dest.read_text())
    if cur.get("holder") == holder:
        dest.unlink()
PY
        echo "WARNING: lock was not published. Another lane may hold it. The local lock was released." >&2
        exit 1
      fi
    fi
    ;;
  unlock)
    path=${1:?usage: coord.sh unlock <path>}
    holder=${COORD_ALIAS:-${USER:-agent}}
    if [ "$COORD" != "git" ] && use_bdh && bdh_ok :aweb unlock "$path"; then
      exit 0
    fi
    python3 - "$lock_dir" "$path" "$holder" <<'PY'
import hashlib, json, pathlib, sys
lock_dir, path, holder = sys.argv[1:]
dest = pathlib.Path(lock_dir) / (hashlib.sha256(path.encode()).hexdigest()[:16] + ".json")
if not dest.exists():
    sys.exit(0)
cur = json.loads(dest.read_text())
if cur.get("holder") != holder:
    sys.exit(f"ERROR: {path} is locked by {cur.get('holder')}")
dest.unlink()
print("unlocked", path)
PY
    if sync_wanted; then
      if ! python3 "$bin/coord_sync.py" push; then
        echo "WARNING: unlock is local until scripts/coord.sh sync push succeeds." >&2
        exit 1
      fi
    fi
    ;;
  sync)
    mode=${1:-push}
    case "$mode" in
      pull|push) python3 "$bin/coord_sync.py" "$mode" ;;
      *) echo "usage: coord.sh sync pull|push" >&2; exit 2 ;;
    esac
    ;;
  *)
    echo "usage: scripts/coord.sh ready|claim|unclaim|close|pull|push|mail-send|mail-list|lock|unlock|sync" >&2
    exit 2
    ;;
esac
