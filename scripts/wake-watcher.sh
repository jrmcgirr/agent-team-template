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
  set -a
  # shellcheck disable=SC1090
  source "$coord_file"
  set +a
  alias_name=${COORD_ALIAS:-$alias_name}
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
  local dir=$root/.agent-team/pending/$alias_name
  if [ -n "${WAKE_PENDING_DIR:-}" ]; then
    dir=$WAKE_PENDING_DIR/$alias_name
  fi
  mkdir -p "$dir"
  printf '%s\n' "$prompt" >"$dir/$1.txt"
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
    bad = proc.returncode != 0 or any(tok in text for tok in ("BeadHub error", "403", "500", "creating policy version"))
    if bad:
        print("WARNING: BeadHub mail list failed; watching coordination/mail only", file=sys.stderr)
    else:
        try:
            data = json.loads(proc.stdout or "[]")
        except json.JSONDecodeError:
            print("WARNING: BeadHub mail list was not JSON this watcher understands; watching coordination/mail only", file=sys.stderr)
            data = None
        rows = data
        if isinstance(data, dict):
            rows = data.get("messages") or data.get("mail") or data.get("items") or []
        if isinstance(rows, list):
            for item in rows:
                if not isinstance(item, dict) or not item.get("id"):
                    continue
                dest = item.get("to") or item.get("recipient") or item.get("alias")
                if dest == alias:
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
