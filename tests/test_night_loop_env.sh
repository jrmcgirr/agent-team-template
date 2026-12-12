#!/usr/bin/env bash
# loop.sh selects the adapter and does not pass real secrets into that process.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

night=$tmp/night
ws=$tmp/ws
mkdir -p "$night/trusted/night" "$night/agents" "$night/trusted" "$tmp/bin" "$ws"
cp night/NIGHT_PROMPT.md "$night/trusted/night/NIGHT_PROMPT.md"
printf '%s\n' "bead-allowed" >"$night/trusted/night/approved-beads.txt"
cp AGENTS.md "$night/trusted/AGENTS.md"
cp night/allowlist_ready.py "$night/allowlist_ready.py"
cp -a night/agents/. "$night/agents/"

git init -q --bare "$tmp/remote.git"
git init -q "$ws"
git -C "$ws" config user.email test@example.com
git -C "$ws" config user.name test
echo start >"$ws/README.md"
git -C "$ws" add README.md
git -C "$ws" commit -q -m start
git -C "$ws" branch -M main
git -C "$ws" branch night
git -C "$ws" remote add origin "$tmp/remote.git"
git -C "$ws" push -q origin main
git -C "$ws" push -q origin night

cat >"$tmp/bin/stub" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$STUB_LOG"
env >"$STUB_ENV"
exit 0
EOF
chmod 755 "$tmp/bin/stub"
for bin in claude codex gemini grok aider agent; do
  cp "$tmp/bin/stub" "$tmp/bin/$bin"
done
cat >"$tmp/bin/bdh" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "ready" ]; then
  printf '%s\n' '[]'
fi
exit 0
EOF
chmod 755 "$tmp/bin/bdh"

run_agent() {
  local name=$1
  STUB_LOG=$tmp/args STUB_ENV=$tmp/env \
    GH_TOKEN=super-secret-token ANTHROPIC_API_KEY=super-secret-anthropic \
    OPENAI_API_KEY=super-secret-openai GEMINI_API_KEY=super-secret-gemini \
    XAI_API_KEY=super-secret-xai CLAUDE_CODE_OAUTH_TOKEN=super-secret-oauth \
    BEADHUB_API_KEY=super-secret-beadhub \
    PATH="$tmp/bin:$PATH" AGENT="$name" REPO=example/sample BEADHUB_PROJECT=sample \
    BEADHUB_ALIAS=night-test NIGHT_HOURS=1 NIGHT_SLEEP=0 SESSION_TIMEOUT=10s \
    NIGHT_ROOT="$night" NIGHT_WORKSPACE="$ws" NIGHT_AGENT_RUN="$night/agents/run-agent.sh" \
    NIGHT_READY_PY="$night/allowlist_ready.py" \
    bash night/loop.sh >"$tmp/loop.out" 2>"$tmp/loop.err" || {
      echo "ERROR: loop failed for $name"
      cat "$tmp/loop.err" >&2
      exit 1
    }
  if grep -q 'super-secret' "$tmp/env"; then
    echo "ERROR: $name process saw a real secret"
    exit 1
  fi
  if ! grep -q 'local-proxy-placeholder' "$tmp/env"; then
    echo "ERROR: $name process did not receive the GH_TOKEN placeholder"
    exit 1
  fi
}

run_agent claude
grep -q -- '--dangerously-skip-permissions' "$tmp/args"
grep -q -- '--max-turns' "$tmp/args"
run_agent codex
grep -q -- '--yolo' "$tmp/args"
run_agent gemini
grep -q -- '--approval-mode=yolo' "$tmp/args"
run_agent grok
grep -q -- '--always-approve' "$tmp/args"
run_agent aider
grep -q -- '--message-file' "$tmp/args"
echo "ok     night loop env"
