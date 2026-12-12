#!/usr/bin/env bash
# One night container. The prompt, allowlist, and this script come from the image
# (/opt/night), not from the night branch this process is allowed to write to.
# Secrets are not in this environment; the egress proxy injects them.
set -uo pipefail

: "${REPO:?}" "${BEADHUB_PROJECT:?}" "${BEADHUB_ALIAS:?}"
END=$(( $(date +%s) + ${NIGHT_HOURS:-8} * 3600 ))
WS=/home/agent/workspace
PROMPT_SRC=/opt/night/trusted/night/NIGHT_PROMPT.md
ALLOW=/opt/night/trusted/night/approved-beads.txt
AGENT_RUN=/opt/night/agents/run-agent.sh

log() { echo "[$(date +%H:%M:%S) $BEADHUB_ALIAS] $*"; }

cd "$WS" || exit 1
mkdir -p agent_logs
n=0
while [ "$(date +%s)" -lt "$END" ]; do
  n=$((n + 1))
  git fetch --quiet origin
  git switch --quiet night && git reset --quiet --hard origin/night && git clean -fdq
  # Instructions the model reads first are the image copies, over the branch.
  for trusted in AGENTS.md GEMINI.md GROK.md CONVENTIONS.md devin.md CLAUDE.md; do
    if [ -f "/opt/night/trusted/$trusted" ]; then
      cp -f "/opt/night/trusted/$trusted" "$WS/$trusted"
    fi
  done
  bdh dolt pull >/dev/null 2>&1 || log "WARN: dolt pull failed"

  prompt=$(mktemp)
  cat "$PROMPT_SRC" >"$prompt"
  printf '\n%s\n' "You may claim only these bead ids (baked into the image; the night-ok label is not enough):" >>"$prompt"
  grep -vE '^[[:space:]]*(#|$)' "$ALLOW" >>"$prompt" || true

  log "session $n starting (AGENT=${AGENT:-claude})"
  started=$(date +%s)
  timeout "${SESSION_TIMEOUT:-45m}" bash "$AGENT_RUN" "$prompt" \
    &>"agent_logs/session-$(date +%Y%m%d-%H%M%S).log"
  log "session $n exited with $?"
  rm -f "$prompt"

  if [ $(( $(date +%s) - started )) -lt 120 ]; then
    short=$(( ${short:-0} + 1 ))
    if [ "$short" -ge 3 ]; then
      log "3 short sessions in a row; stopping (check the session logs and bdh :status)"
      bdh :aweb mail send "${NIGHT_ALERT_ALIAS:-__COORDINATOR__}" "$BEADHUB_ALIAS stopped: 3 sessions in a row did no work" >/dev/null 2>&1 || true
      break
    fi
  else
    short=0
  fi

  ready=$(mktemp)
  bdh ready --json >"$ready" 2>/dev/null || true
  if ! python3 /opt/night/allowlist_ready.py "$ALLOW" "$ready"; then
    log "no allowlisted beads ready; stopping"
    rm -f "$ready"
    break
  fi
  rm -f "$ready"
  sleep 10
done
log "done"
