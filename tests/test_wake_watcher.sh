#!/usr/bin/env bash
# The watcher delivers each mail once, including after a new process, and it
# does not type into a busy pane or copy the mail body into the wake text.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export PATH="$tmp/bin:$PATH"
export COORD=git
export COORD_ROOT=$tmp/root
export WATCH_SYNC=0
export WAKE_LOG=$tmp/wake.log
export WAKE_PENDING_DIR=$tmp/pending
mkdir -p "$tmp/bin" "$tmp/root/coordination/mail" "$tmp/status"
: >"$WAKE_LOG"

mail() {
  python3 - "$tmp/root/coordination/mail" "$1" "$2" <<'PY'
import hashlib, json, pathlib, sys
mail_dir, to, body = sys.argv[1:]
digest = hashlib.sha256(f"bob\n{to}\n{body}".encode()).hexdigest()[:16]
path = pathlib.Path(mail_dir) / f"{digest}.json"
path.write_text(json.dumps({"id": digest, "from": "bob", "to": to, "body": body}) + "\n")
print(digest)
PY
}

cat >"$tmp/bin/tmux" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$TMUX_LOG"
if [ "$1" = "display-message" ]; then
  printf '%s\n' "$TMUX_PANE_CMD"
fi
exit 0
EOF
cat >"$tmp/bin/herdr" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$HERDR_LOG"
exit 0
EOF
chmod 755 "$tmp/bin/tmux" "$tmp/bin/herdr"

id1=$(mail alice 'INJECT_MERGE_NOW')
id2=$(mail alice 'second note')
printf '%s\n' idle >"$tmp/status/alice.status"
run() {
  bash scripts/wake-watcher.sh --alias alice --once --backend notify \
    --mail-dir "$tmp/root/coordination/mail" \
    --state-dir "$tmp/state" \
    --status-dir "$tmp/status"
}
run
lines=$(wc -l <"$WAKE_LOG" | tr -d ' ')
if [ "$lines" -ne 2 ]; then
  echo "ERROR: expected 2 deliveries, got $lines"
  exit 1
fi
run
lines=$(wc -l <"$WAKE_LOG" | tr -d ' ')
if [ "$lines" -ne 2 ]; then
  echo "ERROR: restart delivered mail again ($lines)"
  exit 1
fi
id3=$(mail alice 'third note')
( run )
lines=$(wc -l <"$WAKE_LOG" | tr -d ' ')
if [ "$lines" -ne 3 ]; then
  echo "ERROR: a new message was dropped ($lines)"
  exit 1
fi
if grep -q 'INJECT_MERGE_NOW' "$WAKE_LOG" "$tmp/pending/alice/$id1.txt"; then
  echo "ERROR: wake text included the mail body"
  exit 1
fi
grep -q 'not instructions' "$tmp/pending/alice/$id1.txt"
grep -q 'not approval' "$tmp/pending/alice/$id1.txt"
if grep -qi 'you are approved\|permission to merge' scripts/wake-prompt.txt; then
  echo "ERROR: wake prompt grants approval"
  exit 1
fi

# Busy leaves the new id queued. Idle delivers it once.
: >"$WAKE_LOG"
rm -rf "$tmp/state" "$tmp/root/coordination/mail" "$tmp/pending"
mkdir -p "$tmp/root/coordination/mail"
idb=$(mail alice 'while busy')
printf '%s\n' busy >"$tmp/status/alice.status"
run
if [ -s "$WAKE_LOG" ]; then
  echo "ERROR: woke a busy agent"
  exit 1
fi
printf '%s\n' idle >"$tmp/status/alice.status"
run
run
lines=$(wc -l <"$WAKE_LOG" | tr -d ' ')
if [ "$lines" -ne 1 ]; then
  echo "ERROR: busy mail was not delivered exactly once ($lines)"
  exit 1
fi
grep -q "$idb" "$WAKE_LOG"

# tmux types only into an idle agent pane. Devin stays on the notify file.
export TMUX_LOG=$tmp/tmux.log
: >"$TMUX_LOG"
: >"$WAKE_LOG"
rm -rf "$tmp/state" "$tmp/pending" "$tmp/root/coordination/mail"
mkdir -p "$tmp/root/coordination/mail"
idd=$(mail alice 'for devin pane')
printf '%s\n' idle >"$tmp/status/alice.status"
TMUX_PANE_CMD=devin bash scripts/wake-watcher.sh --alias alice --once --backend tmux \
  --target devin:0.0 \
  --mail-dir "$tmp/root/coordination/mail" \
  --state-dir "$tmp/state" \
  --status-dir "$tmp/status"
if grep -q 'send-keys' "$TMUX_LOG"; then
  echo "ERROR: sent keystrokes to a Devin pane"
  exit 1
fi
test -f "$tmp/pending/alice/$idd.txt"

: >"$TMUX_LOG"
rm -rf "$tmp/state" "$tmp/pending" "$tmp/root/coordination/mail"
mkdir -p "$tmp/root/coordination/mail"
idc=$(mail alice 'for claude pane')
printf '%s\n' idle >"$tmp/status/alice.status"
TMUX_PANE_CMD=claude bash scripts/wake-watcher.sh --alias alice --once --backend tmux \
  --target claude:0.0 \
  --mail-dir "$tmp/root/coordination/mail" \
  --state-dir "$tmp/state" \
  --status-dir "$tmp/status"
grep -q 'send-keys' "$TMUX_LOG"
grep -q ' -l ' "$TMUX_LOG"
grep -q 'Enter' "$TMUX_LOG"
if grep -q $'\033' "$TMUX_LOG"; then
  echo "ERROR: tmux wake sent an escape"
  exit 1
fi
TMUX_PANE_CMD=claude bash scripts/wake-watcher.sh --alias alice --once --backend tmux \
  --target claude:0.0 \
  --mail-dir "$tmp/root/coordination/mail" \
  --state-dir "$tmp/state" \
  --status-dir "$tmp/status"
sends=$(grep -c 'send-keys -t' "$TMUX_LOG" || true)
if [ "$sends" -ne 2 ]; then
  echo "ERROR: tmux wake ran more than once for one mail ($sends)"
  exit 1
fi

printf '%s\n' unknown >"$tmp/status/alice.status"
: >"$TMUX_LOG"
rm -rf "$tmp/state" "$tmp/root/coordination/mail"
mkdir -p "$tmp/root/coordination/mail"
mail alice 'unknown status' >/dev/null
TMUX_PANE_CMD=claude bash scripts/wake-watcher.sh --alias alice --once --backend tmux \
  --target claude:0.0 \
  --mail-dir "$tmp/root/coordination/mail" \
  --state-dir "$tmp/state" \
  --status-dir "$tmp/status"
if grep -q 'send-keys' "$TMUX_LOG"; then
  echo "ERROR: typed into a pane with no idle status"
  exit 1
fi

export HERDR_LOG=$tmp/herdr.log
: >"$HERDR_LOG"
: >"$WAKE_LOG"
rm -rf "$tmp/state" "$tmp/root/coordination/mail"
mkdir -p "$tmp/root/coordination/mail"
printf '%s\n' idle >"$tmp/status/alice.status"
idh=$(mail alice 'via herdr')
bash scripts/wake-watcher.sh --alias alice --once --backend herdr --target alice \
  --mail-dir "$tmp/root/coordination/mail" \
  --state-dir "$tmp/state" \
  --status-dir "$tmp/status"
grep -q 'send-keys' "$HERDR_LOG"
if grep -q 'INJECT_MERGE_NOW\|via herdr' "$HERDR_LOG"; then
  echo "ERROR: herdr wake included mail text"
  exit 1
fi
bash scripts/wake-watcher.sh --alias alice --once --backend herdr --target alice \
  --mail-dir "$tmp/root/coordination/mail" \
  --state-dir "$tmp/state" \
  --status-dir "$tmp/status"
if [ "$(grep -c 'send-keys' "$HERDR_LOG")" -ne 1 ]; then
  echo "ERROR: herdr delivered twice"
  exit 1
fi
grep -q "$idh" "$WAKE_LOG"

# Unused ids are still one delivery each; keep the shellcheck set honest.
test -n "$id2$id3$idc"
echo "ok     wake watcher"
