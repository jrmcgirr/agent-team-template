#!/usr/bin/env bash
# Clone night and register this container's BeadHub identity. Runs as the agent
# user, once, before any model process. The API key is in this process only.
set -euo pipefail
: "${REPO:?}" "${BEADHUB_PROJECT:?}" "${BEADHUB_ALIAS:?}" "${BEADHUB_API_KEY:?}"
WS=/home/agent/workspace

git config --global http.proxy "${HTTPS_PROXY:-http://127.0.0.1:8888}"
git config --global https.proxy "${HTTPS_PROXY:-http://127.0.0.1:8888}"
git config --global http.sslCAInfo "${GIT_SSL_CAINFO:-/etc/ssl/certs/ca-certificates.crt}"
git config --global url."https://github.com/".insteadOf "git@github.com:"
git config --global --add url."https://github.com/".insteadOf "ssh://git@github.com/"
git config --global user.name "$BEADHUB_ALIAS (night agent)"
git config --global user.email "$BEADHUB_ALIAS@night.invalid"
git config --global core.hooksPath /opt/night/trusted/hooks

git clone "https://github.com/$REPO.git" "$WS"
cd "$WS"
git switch night
bd bootstrap
bdh :init --project "$BEADHUB_PROJECT" --alias "$BEADHUB_ALIAS" --role developer \
  --human "night-shift" --api-key "$BEADHUB_API_KEY"
unset BEADHUB_API_KEY
