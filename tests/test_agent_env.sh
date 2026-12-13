#!/usr/bin/env bash
# The agent environment keeps placeholders, not the real secrets.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(GH_TOKEN=super-secret-token ANTHROPIC_API_KEY=super-secret-anthropic \
  BEADHUB_API_KEY=super-secret-beadhub bash night/agent-env.sh dump)
if printf '%s\n' "$out" | grep -q 'super-secret'; then
  echo "ERROR: agent env dump contains a secret"
  exit 1
fi
printf '%s\n' "$out" | grep -qx 'GH_TOKEN=local-proxy-placeholder'
printf '%s\n' "$out" | grep -qx 'ANTHROPIC_API_KEY=local-proxy-placeholder'
if printf '%s\n' "$out" | grep -q '^BEADHUB_API_KEY='; then
  echo "ERROR: BeadHub API key leaked into the default agent env"
  exit 1
fi
echo "ok     agent env"
