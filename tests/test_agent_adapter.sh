#!/usr/bin/env bash
# Adapter selection uses stub binaries so the real CLIs are not required.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/stub" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$STUB_LOG"
EOF
chmod 755 "$tmp/stub"
prompt=$tmp/prompt.txt
printf '%s\n' "do the bead" >"$prompt"

run() {
  local name=$1
  shift
  export STUB_LOG=$tmp/log
  : >"$STUB_LOG"
  PATH="$tmp:$PATH" AGENT="$name" bash night/agents/run-agent.sh "$prompt" >"$tmp/out" 2>"$tmp/err" || {
    echo "ERROR: AGENT=$name failed: $(cat "$tmp/err")"
    exit 1
  }
}

for pair in claude:claude codex:codex gemini:gemini grok:grok aider:aider; do
  name=${pair%%:*}
  bin=${pair##*:}
  cp "$tmp/stub" "$tmp/$bin"
done
cp "$tmp/stub" "$tmp/agent"

run claude
grep -q -- '--dangerously-skip-permissions' "$tmp/log"
grep -q -- '--max-turns' "$tmp/log"
grep -q -- '--max-budget-usd' "$tmp/log"
run codex
grep -q -- '--yolo' "$tmp/log"
grep -q -- 'exec' "$tmp/log"
run gemini
grep -q -- '--approval-mode=yolo' "$tmp/log"
run grok
grep -q -- '--always-approve' "$tmp/log"
grep -q -- '--no-auto-update' "$tmp/log"
run aider
grep -q -- '--message-file' "$tmp/log"
grep -q -- '--yes' "$tmp/log"
run cursor
grep -q -- '--print' "$tmp/log"
grep -q -- '--force' "$tmp/log"

if PATH="$tmp:$PATH" AGENT=devin bash night/agents/run-agent.sh "$prompt" >"$tmp/out" 2>"$tmp/err"; then
  echo "ERROR: AGENT=devin should fail"
  exit 1
fi
grep -q 'TODO' "$tmp/err"
if PATH="$tmp:$PATH" AGENT=not-an-agent bash night/agents/run-agent.sh "$prompt" >"$tmp/out" 2>"$tmp/err"; then
  echo "ERROR: unknown AGENT should fail"
  exit 1
fi
echo "ok     agent adapters"
