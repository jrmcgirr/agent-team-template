#!/usr/bin/env bash
# Token-free watcher. It sleeps, then wakes an idle agent when new mail arrives.
#   scripts/wake-watcher.sh --alias alice --once
#   scripts/wake-watcher.sh --alias alice --interval 30
# Delivered ids live in a state file and survive a restart. The wake text is
# scripts/wake-prompt.txt. The mail body is never copied into that text.
set -euo pipefail
bin=$(cd "$(dirname "$0")" && pwd)
root=${COORD_ROOT:-$(cd "$bin/.." && pwd)}
alias_name=${COORD_ALIAS:-${USER:-agent}}
interval=30
once=0
backend=${WAKE_BACKEND:-notify}
target=${WAKE_TARGET:-}
mail_dir=$root/coordination/mail
state_dir=$root/.agent-team/watcher-state
status_dir=$root/.agent-team/agents
coord_file=${COORD_FILE:-$root/.agent-team/coord.local.env}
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
      COORD) COORD=$val ;;
      COORD_ALIAS) alias_name=$val ;;
    esac
  done <"$coord_file"
fi
while [ $# -gt 0 ]; do
  case "$1" in
    --alias) alias_name=${2:?}; shift 2 ;;
    --interval) interval=${2:?}; shift 2 ;;
    --once) once=1; shift ;;
    --backend) backend=${2:?}; shift 2 ;;
    --target) target=${2:?}; shift 2 ;;
    --mail-dir) mail_dir=${2:?}; shift 2 ;;
    --state-dir) state_dir=${2:?}; shift 2 ;;
    --status-dir) status_dir=${2:?}; shift 2 ;;
    *) echo "usage: wake-watcher.sh [--alias a] [--once] [--backend tmux|herdr|notify] [--target t]" >&2; exit 2 ;;
  esac
done
if ! python3 -c 'import re,sys; v=sys.argv[1]; sys.exit(0 if re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9._-]{0,64}", v) else 1)' "$alias_name"; then
  echo "ERROR: alias has characters the watcher will not use in a path" >&2
  exit 2
fi
mkdir -p "$state_dir" "$mail_dir" "$status_dir"
state=$state_dir/$alias_name.json
prompt=$(cat "$bin/wake-prompt.txt")
if printf '%s\n' "$prompt" | grep -qi 'you are approved\|permission to merge'; then
  echo "ERROR: wake prompt must not grant approval" >&2
  exit 1
fi

delivered() {
  python3 - "$state" "$1" <<'PY'
import json, pathlib, sys
path, mid = sys.argv[1:]
file = pathlib.Path(path)
if not file.exists():
    sys.exit(1)
data = json.loads(file.read_text() or "{}")
sys.exit(0 if mid in data.get("delivered", []) else 1)
PY
}

mark() {
  python3 - "$state" "$1" <<'PY'
import json, pathlib, sys
path, mid = sys.argv[1:]
file = pathlib.Path(path)
data = json.loads(file.read_text()) if file.exists() else {}
ids = data.get("delivered", [])
if mid not in ids:
    ids.append(mid)
data["delivered"] = ids
tmp = file.with_suffix(".tmp")
tmp.write_text(json.dumps(data, indent=2) + "\n")
tmp.replace(file)
PY
}

note() {
  if [ -n "${WAKE_LOG:-}" ]; then
    printf '%s\n' "$1" >>"$WAKE_LOG"
  fi
}

agent_state() {
  local f=$status_dir/$alias_name.status
  if [ -f "$f" ]; then
    tr -d '[:space:]' <"$f"
  else
    printf '%s' unknown
  fi
}

pane_command() {
  if [ "$backend" != "tmux" ] || [ -z "$target" ] || ! command -v tmux >/dev/null 2>&1; then
    printf '%s' ""
    return 0
  fi
  tmux display-message -p -t "$target" '#{pane_current_command}' 2>/dev/null || true
}

idle_enough() {
  local st
  st=$(agent_state)
  if [ "$st" = "busy" ]; then
    return 1
  fi
  if [ "$st" = "idle" ]; then
    return 0
  fi
  # No status file. Do not type into a pane: the agent may be mid-turn.
  if [ "$backend" = "notify" ]; then
    return 0
  fi
  return 1
}

notify_write() {
  local base=$root/.agent-team/pending
  if [ -n "${WAKE_PENDING_DIR:-}" ]; then
    base=$WAKE_PENDING_DIR
  fi
  python3 - "$base" "$alias_name" "$1" "$prompt" <<'PY'
import hashlib, os, re, sys
base, alias, mid, prompt = sys.argv[1:]
safe = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._-]{0,64}")
if not safe.fullmatch(alias):
    sys.exit("ERROR: alias has characters the watcher will not use in a path")
name = mid if safe.fullmatch(mid) else hashlib.sha256(mid.encode()).hexdigest()[:16]
if os.path.lexists(base) and os.path.islink(base):
    sys.exit("ERROR: refusing to write a pending notice through a symlink")
os.makedirs(base, exist_ok=True)
root = os.path.realpath(base)
if os.path.islink(base) or os.path.realpath(base) != root:
    sys.exit("ERROR: refusing to write a pending notice through a symlink")
dest_dir = os.path.join(root, alias)
os.makedirs(dest_dir, exist_ok=True)
if os.path.islink(dest_dir):
    sys.exit("ERROR: refusing to write a pending notice through a symlink")
dest = os.path.join(dest_dir, name + ".txt")
if os.path.islink(dest):
    sys.exit("ERROR: refusing to write a pending notice through a symlink")
if os.path.commonpath([os.path.realpath(dest_dir), root]) != root:
    sys.exit("ERROR: pending path escapes the pending directory")
fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o644)
try:
    os.write(fd, (prompt + "\n").encode())
finally:
    os.close(fd)
PY
  echo "manual: new mail for $alias_name is in coordination/mail. No wake keystrokes were sent."
  note "$1"
}

wake() {
  local id=$1 pane
  case "$backend" in
    notify)
      notify_write "$id"
      ;;
    tmux)
      [ -n "$target" ] || { echo "ERROR: --target is required for tmux" >&2; return 1; }
      pane=$(pane_command)
      case "$pane" in
        claude|codex|gemini|grok|agent|aider)
          # Literal text, then Enter. Never Escape.
          tmux send-keys -t "$target" -l -- "$prompt"
          tmux send-keys -t "$target" Enter
          note "$id"
          ;;
        *)
          echo "WARNING: tmux pane $target is '${pane:-unknown}', not an idle agent. Not sending keystrokes." >&2
          notify_write "$id"
          ;;
      esac
      ;;
    herdr)
      if ! command -v herdr >/dev/null 2>&1; then
        echo "WARNING: herdr is not installed; leaving a manual notice instead" >&2
        notify_write "$id"
        return 0
      fi
      herdr send-keys --session "${target:-$alias_name}" -- "$prompt"
      note "$id"
      ;;
    *)
      echo "ERROR: WAKE_BACKEND must be tmux, herdr, or notify, not '$backend'" >&2
      return 1
      ;;
  esac
}

poll() {
  if [ "${WATCH_SYNC:-1}" = "1" ] && [ -x "$bin/coord.sh" ]; then
    COORD_ROOT=$root bash "$bin/coord.sh" sync pull || echo "WARNING: coordination pull failed; scanning the local mailbox" >&2
  fi
  python3 - "$mail_dir" "$alias_name" <<'PY'
import json, os, pathlib, shutil, subprocess, sys
mail_dir, alias = sys.argv[1:]
ids = []
for path in sorted(pathlib.Path(mail_dir).glob("*.json")):
    try:
        item = json.loads(path.read_text())
    except json.JSONDecodeError:
        continue
    if item.get("to") == alias and item.get("id"):
        ids.append(item["id"])

coord = os.environ.get("COORD", "auto")
if coord != "git" and shutil.which("bdh"):
    proc = subprocess.run(["bdh", ":aweb", "mail", "list", "--all", "--json"], capture_output=True, text=True)
    text = (proc.stdout or "") + (proc.stderr or "")
    for key in ("BEADHUB_API_KEY", "GEMINI_API_KEY", "ANTHROPIC_API_KEY", "OPENAI_API_KEY", "XAI_API_KEY", "GH_TOKEN"):
        secret = os.environ.get(key) or ""
        if len(secret) >= 6:
            text = text.replace(secret, "***redacted***")
    # Status comes from the exit code and a structured error line, not from
    # digits that happen to sit in a message body.
    import re
    err = re.search(r"(?m)^BeadHub error \((\d+)\)", proc.stderr or "")
    failed = proc.returncode != 0 or (err is not None and int(err.group(1)) >= 400)
    data = None
    if not failed:
        try:
            data = json.loads(proc.stdout or "[]")
        except json.JSONDecodeError:
            print("WARNING: BeadHub mail list was not JSON this watcher understands; watching coordination/mail only", file=sys.stderr)
    else:
        print("WARNING: BeadHub mail list failed; watching coordination/mail only", file=sys.stderr)
    rows = data
    if isinstance(data, dict):
        rows = data.get("messages") or data.get("mail") or data.get("items") or []
    if isinstance(rows, list):
        for item in rows:
            if not isinstance(item, dict) or not item.get("id"):
                continue
            dest = item.get("to") or item.get("recipient") or item.get("alias")
            # The inbox is already this alias's mail. A missing recipient still counts.
            if dest in (None, alias):
                ids.append(str(item["id"]))
    elif data is not None:
        print("WARNING: BeadHub mail list was not a list of messages; watching coordination/mail only", file=sys.stderr)
for mid in ids:
    print(mid)
PY
}

export COORD="${COORD:-auto}"

run_once() {
  local id
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    if delivered "$id"; then
      continue
    fi
    if ! idle_enough; then
      echo "skip: $alias_name is not idle; leaving mail $id queued" >&2
      continue
    fi
    wake "$id"
    mark "$id"
  done < <(poll)
}

if [ "$once" -eq 1 ]; then
  run_once
  exit 0
fi
while true; do
  run_once
  sleep "$interval"
done
