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
# The file is data, not a script. Only COORD and COORD_ALIAS are accepted.
if [ -f "$coord_file" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|\#*) continue ;;
      COORD=*|COORD_ALIAS=*) ;;
      *) echo "ERROR: $coord_file may only set COORD and COORD_ALIAS" >&2; exit 1 ;;
    esac
    key=${line%%=*}
    val=${line#*=}
    case "$key" in
      COORD)
        case "$val" in
          auto|git|beadhub) COORD=$val ;;
          *) echo "ERROR: COORD must be auto, git, or beadhub" >&2; exit 1 ;;
        esac
        ;;
      COORD_ALIAS)
        if ! python3 -c 'import re,sys; v=sys.argv[1]; sys.exit(0 if re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9._-]{0,64}", v) else 1)' "$val"; then
          echo "ERROR: COORD_ALIAS has characters this tool will not use as an identity" >&2
          exit 1
        fi
        COORD_ALIAS=$val
        ;;
    esac
  done <"$coord_file"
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

# Classify a bdh result from its exit code and a structured error line.
# A 403 or a wrapper denial is a refusal. A 5xx or a missing binary is an outage.
# Digits that merely appear in a bead id are not a status.
classify_bdh() {
  python3 -c '
import re, sys
text = sys.stdin.read()
rc = int(sys.argv[1])
structured = re.search(r"(?m)^BeadHub error \((\d+)\)", text)
http = re.search(r"(?m)^HTTP/? ?(\d{3})\b", text)
code = None
if structured:
    code = int(structured.group(1))
elif http:
    code = int(http.group(1))
if code in (401, 403):
    print("denied")
elif code is not None and code >= 500:
    print("outage")
elif re.search(r"(?m)^bdh-wrapper:", text):
    print("denied")
elif rc == 0:
    print("ok")
elif rc in (126, 127):
    print("outage")
else:
    print("unclassified")
' "$1"
}

bdh_invoke() {
  local out rc
  set +e
  out=$(bdh "$@" 2>&1)
  rc=$?
  set -e
  BDH_OUT=$(printf '%s\n' "$out" | scrub)
  BDH_CLASS=$(printf '%s\n' "$BDH_OUT" | classify_bdh "$rc")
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

night_claim_allowed() {
  local id=$1 allow
  allow=${NIGHT_ALLOWLIST:-}
  [ -n "$allow" ] || return 0
  if [ ! -f "$allow" ] || ! grep -qx -- "$id" "$allow"; then
    echo "ERROR: $id is not on the night allowlist. Refusing to claim it with bdh or bd." >&2
    exit 1
  fi
}

cmd=${1:-}
shift || true
case "$cmd" in
  ready)
    if use_bdh; then
      bdh_invoke ready "$@"
      if [ "$BDH_CLASS" = "ok" ]; then
        printf '%s\n' "$BDH_OUT"
        exit 0
      fi
      if [ "$COORD" = "beadhub" ]; then
        echo "ERROR: BeadHub refused ready and COORD=beadhub forbids a silent fallback." >&2
        printf '%s\n' "$BDH_OUT" >&2
        exit 1
      fi
      warn_git
      printf '%s\n' "$BDH_OUT" >&2
    fi
    bd ready "$@"
    ;;
  claim)
    id=${1:?usage: coord.sh claim <id>}
    night_claim_allowed "$id"
    if use_bdh; then
      bdh_invoke update "$id" --claim
      if [ "$BDH_CLASS" = "ok" ]; then
        bdh_invoke dolt push
        if [ "$BDH_CLASS" != "ok" ]; then
          echo "WARNING: BeadHub accepted the claim but did not push it." >&2
          exit 1
        fi
        exit 0
      fi
      if [ "$COORD" = "beadhub" ] || [ "$BDH_CLASS" != "outage" ]; then
        echo "ERROR: BeadHub refused the claim. Not falling back to a local claim." >&2
        printf '%s\n' "$BDH_OUT" >&2
        exit 1
      fi
      warn_git
      printf '%s\n' "$BDH_OUT" >&2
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
    if use_bdh; then
      bdh_invoke unclaim "$id"
      if [ "$BDH_CLASS" = "ok" ]; then exit 0; fi
      if [ "$COORD" = "beadhub" ] || [ "$BDH_CLASS" != "outage" ]; then
        echo "ERROR: BeadHub refused unclaim. Not falling back." >&2
        exit 1
      fi
      warn_git
    fi
    bd unclaim "$id"
    bd dolt push >/dev/null 2>&1 || echo "WARNING: bd dolt push failed after unclaim" >&2
    ;;
  close)
    id=${1:?usage: coord.sh close <id>}
    if use_bdh; then
      bdh_invoke close "$id"
      if [ "$BDH_CLASS" = "ok" ]; then
        bdh_invoke dolt push
        if [ "$BDH_CLASS" != "ok" ]; then
          echo "WARNING: BeadHub close was not pushed." >&2
          exit 1
        fi
        exit 0
      fi
      if [ "$COORD" = "beadhub" ] || [ "$BDH_CLASS" != "outage" ]; then
        echo "ERROR: BeadHub refused close. Not falling back." >&2
        exit 1
      fi
      warn_git
    fi
    bd close "$id"
    bd dolt push >/dev/null 2>&1 || echo "WARNING: bd dolt push failed after close" >&2
    ;;
  pull)
    if use_bdh; then
      bdh_invoke dolt pull
      if [ "$BDH_CLASS" = "ok" ]; then
        printf '%s\n' "$BDH_OUT"
        exit 0
      fi
      if [ "$COORD" = "beadhub" ]; then
        echo "ERROR: BeadHub refused pull and COORD=beadhub forbids a silent fallback." >&2
        exit 1
      fi
      warn_git
    fi
    bd dolt pull
    ;;
  push)
    if use_bdh; then
      bdh_invoke dolt push
      if [ "$BDH_CLASS" = "ok" ]; then
        printf '%s\n' "$BDH_OUT"
        exit 0
      fi
      if [ "$COORD" = "beadhub" ]; then
        echo "ERROR: BeadHub refused push and COORD=beadhub forbids a silent fallback." >&2
        exit 1
      fi
      warn_git
    fi
    bd dolt push
    ;;
  mail-send)
    to=${1:?usage: coord.sh mail-send <to> <message>}
    body=${2:?}
    from=${COORD_ALIAS:-${USER:-agent}}
    if [ "$COORD" != "git" ] && use_bdh; then
      bdh_invoke :aweb mail send "$to" "$body"
      if [ "$BDH_CLASS" = "ok" ]; then
        printf '%s\n' "$BDH_OUT"
        exit 0
      fi
      if [ "$COORD" = "beadhub" ]; then
        echo "ERROR: BeadHub refused mail-send and COORD=beadhub forbids a silent fallback." >&2
        exit 1
      fi
      warn_git
    fi
    python3 "$bin/coord_sync.py" write-mail "$from" "$to" "$body"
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
import json, os, pathlib, sys
mail_dir, alias = sys.argv[1:]
rows = []
for path in sorted(pathlib.Path(mail_dir).glob("*.json")):
    if path.is_symlink():
        continue
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd, "r", encoding="utf-8") as fh:
            item = json.load(fh)
    except (OSError, json.JSONDecodeError):
        continue
    if item.get("to") == alias:
        rows.append(item)
print(json.dumps(rows))
PY
    ;;
  lock)
    path=${1:?usage: coord.sh lock <path>}
    holder=${COORD_ALIAS:-${USER:-agent}}
    if [ "$COORD" != "git" ] && use_bdh; then
      bdh_invoke :aweb lock "$path"
      if [ "$BDH_CLASS" = "ok" ]; then
        printf '%s\n' "$BDH_OUT"
        exit 0
      fi
      if [ "$COORD" = "beadhub" ] || [ "$BDH_CLASS" != "outage" ]; then
        echo "ERROR: BeadHub refused the lock. Not falling back to a local lock." >&2
        exit 1
      fi
      warn_git
    fi
    python3 "$bin/coord_sync.py" write-lock "$path" "$holder"
    if sync_wanted; then
      if ! python3 "$bin/coord_sync.py" push; then
        python3 "$bin/coord_sync.py" remove-lock "$path" "$holder" >/dev/null 2>&1 || true
        echo "WARNING: lock was not published. Another lane may hold it. The local lock was released." >&2
        exit 1
      fi
    fi
    ;;
  unlock)
    path=${1:?usage: coord.sh unlock <path>}
    holder=${COORD_ALIAS:-${USER:-agent}}
    if [ "$COORD" != "git" ] && use_bdh; then
      bdh_invoke :aweb unlock "$path"
      if [ "$BDH_CLASS" = "ok" ]; then
        printf '%s\n' "$BDH_OUT"
        exit 0
      fi
      if [ "$COORD" = "beadhub" ] || [ "$BDH_CLASS" != "outage" ]; then
        echo "ERROR: BeadHub refused unlock. Not falling back." >&2
        exit 1
      fi
      warn_git
    fi
    python3 "$bin/coord_sync.py" remove-lock "$path" "$holder"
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
