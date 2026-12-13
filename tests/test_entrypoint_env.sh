#!/usr/bin/env bash
# entrypoint drops to the agent with placeholders only. Needs passwordless sudo
# to create the proxy and agent users; skipped where that is not available.
# The firewall and DNS checks need Docker, which this test does not start.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! sudo -n true 2>/dev/null; then
  echo "skip   entrypoint env (sudo required)"
  exit 0
fi

tmp=$(mktemp -d)
cleanup() {
  sudo -n pkill -f "egress_proxy.py --listen 127.0.0.1:${port:-8877}" 2>/dev/null || true
  sudo -n rm -rf "$tmp/run"
  rm -rf "$tmp"
}
trap cleanup EXIT
root=$tmp/night
mkdir -p "$root/allowlists" "$root/trusted/scripts" "$tmp/bin"
cp night/allowlists/common.txt night/allowlists/claude.txt "$root/allowlists/"
cp night/egress_proxy.py night/write-dnsmasq.sh night/agent-env.sh "$root/"
cp scripts/protected-paths.txt "$root/trusted/scripts/protected-paths.txt"
chmod -R a+rX "$tmp"
cat >"$tmp/bin/preflight.sh" <<'EOF'
#!/bin/sh
env
EOF
chmod 755 "$tmp/bin/preflight.sh"

agent=nighttest-agent
proxy=nighttest-proxy
sudo -n useradd -m -s /bin/bash "$agent" 2>/dev/null || true
sudo -n useradd -r -s /usr/sbin/nologin "$proxy" 2>/dev/null || true
port=8877
log=$tmp/entry.out
# The redirect is opened by this user on purpose; sudo only applies to the command.
# shellcheck disable=SC2024
sudo -n env \
  NIGHT_ROOT="$root" NIGHT_RUN="$tmp/run" NIGHT_FIREWALL=off NIGHT_TRUST_SYSTEM_CA=0 \
  NIGHT_AGENT_USER="$agent" NIGHT_PROXY_USER="$proxy" NIGHT_PROXY_PORT="$port" \
  NIGHT_SECRETS_DIR="$tmp/run/secrets" \
  REPO=example/sample BEADHUB_PROJECT=sample AGENT=claude \
  GH_TOKEN=super-secret-token ANTHROPIC_API_KEY=super-secret-anthropic \
  OPENAI_API_KEY=super-secret-openai GEMINI_API_KEY=super-secret-gemini \
  XAI_API_KEY=super-secret-xai CLAUDE_CODE_OAUTH_TOKEN=super-secret-oauth \
  PATH="$tmp/bin:/usr/local/bin:/usr/bin:/bin" \
  bash night/entrypoint.sh bash "$tmp/bin/preflight.sh" >"$log" 2>"$tmp/entry.err" || {
    echo "ERROR: entrypoint failed"
    cat "$tmp/entry.err" >&2
    exit 1
  }
# The proxy is a background process of the entrypoint, which has been replaced.
# Stop it so the test does not leave it running.
if [ -f /tmp/egress-proxy.log ]; then
  sudo -n pkill -f "egress_proxy.py --listen 127.0.0.1:$port" 2>/dev/null || true
fi
if grep -q 'super-secret' "$log"; then
  echo "ERROR: entrypoint agent env contained a real secret"
  exit 1
fi
grep -q 'GH_TOKEN=local-proxy-placeholder' "$log"
grep -q 'ANTHROPIC_API_KEY=local-proxy-placeholder' "$log"
echo "ok     entrypoint env"
