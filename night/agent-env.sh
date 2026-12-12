#!/usr/bin/env bash
# Environment of the agent process. Long-lived secrets are never copied in.
# Placeholders are fixed strings so the CLI sends a header the proxy can replace.
#   night/agent-env.sh dump
#   night/agent-env.sh exec -- command...
set -euo pipefail

secrets=${NIGHT_SECRETS_DIR:-/run/night/secrets}

have() {
  local file=$1 var=$2
  [ -f "$secrets/$file" ] || [ -n "${!var:-}" ]
}

build_pairs() {
  pairs=()
  add() { pairs+=("$1"); }
  add "HOME=/home/agent"
  add "USER=agent"
  add "LOGNAME=agent"
  add "PATH=/usr/local/bin:/usr/bin:/bin"
  add "REPO=${REPO:-}"
  add "BEADHUB_PROJECT=${BEADHUB_PROJECT:-}"
  add "BEADHUB_ALIAS=${BEADHUB_ALIAS:-}"
  add "NIGHT_HOURS=${NIGHT_HOURS:-8}"
  add "SESSION_TIMEOUT=${SESSION_TIMEOUT:-45m}"
  add "NIGHT_MAX_TURNS=${NIGHT_MAX_TURNS:-30}"
  add "NIGHT_MAX_BUDGET_USD=${NIGHT_MAX_BUDGET_USD:-2}"
  add "AGENT=${AGENT:-claude}"
  add "NIGHT_ALERT_ALIAS=${NIGHT_ALERT_ALIAS:-}"
  add "NIGHT_BEADHUB_CONFIGURED=${NIGHT_BEADHUB_CONFIGURED:-no}"
  add "GIT_GUARD_MODE=night"
  add "NIGHT_ALLOWLIST=${NIGHT_ALLOWLIST:-/opt/night/trusted/night/approved-beads.txt}"
  add "HTTPS_PROXY=${HTTPS_PROXY:-http://127.0.0.1:8888}"
  add "HTTP_PROXY=${HTTP_PROXY:-http://127.0.0.1:8888}"
  add "NO_PROXY=127.0.0.1,localhost"
  add "http_proxy=${HTTP_PROXY:-http://127.0.0.1:8888}"
  add "https_proxy=${HTTPS_PROXY:-http://127.0.0.1:8888}"
  add "no_proxy=127.0.0.1,localhost"
  add "SSL_CERT_FILE=${SSL_CERT_FILE:-/etc/ssl/certs/ca-certificates.crt}"
  add "GIT_SSL_CAINFO=${GIT_SSL_CAINFO:-/etc/ssl/certs/ca-certificates.crt}"
  add "REQUESTS_CA_BUNDLE=${REQUESTS_CA_BUNDLE:-/etc/ssl/certs/ca-certificates.crt}"
  add "CURL_CA_BUNDLE=${CURL_CA_BUNDLE:-/etc/ssl/certs/ca-certificates.crt}"
  add "NODE_EXTRA_CA_CERTS=${NODE_EXTRA_CA_CERTS:-/opt/night/ca.crt}"
  add "GH_TOKEN=local-proxy-placeholder"
  if have anthropic_api_key ANTHROPIC_API_KEY; then
    add "ANTHROPIC_API_KEY=local-proxy-placeholder"
  fi
  if have anthropic_oauth_token CLAUDE_CODE_OAUTH_TOKEN; then
    add "CLAUDE_CODE_OAUTH_TOKEN=local-proxy-placeholder"
  fi
  if have openai_api_key OPENAI_API_KEY; then
    add "OPENAI_API_KEY=local-proxy-placeholder"
  fi
  if have gemini_api_key GEMINI_API_KEY || have gemini_api_key GOOGLE_API_KEY; then
    add "GEMINI_API_KEY=local-proxy-placeholder"
  fi
  if have xai_api_key XAI_API_KEY; then
    add "XAI_API_KEY=local-proxy-placeholder"
  fi
  # Only the one-shot BeadHub registration sets this. The model process must not.
  if [ "${NIGHT_INCLUDE_BEADHUB_KEY:-}" = "1" ] && [ -n "${BEADHUB_API_KEY:-}" ]; then
    add "BEADHUB_API_KEY=${BEADHUB_API_KEY}"
  fi
}

case ${1:-} in
  dump)
    build_pairs
    printf '%s\n' "${pairs[@]}"
    ;;
  exec)
    shift
    [ "${1:-}" = "--" ] && shift
    build_pairs
    exec env -i "${pairs[@]}" "$@"
    ;;
  *)
    echo "usage: agent-env.sh dump | exec -- command" >&2
    exit 2
    ;;
esac
