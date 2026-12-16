#!/usr/bin/env bash
# One night container. The prompt, allowlist, and this script come from the image
# (/opt/night), not from the night branch this process is allowed to write to.
# Secrets are not in this environment; the egress proxy injects them.
set -uo pipefail

: "${REPO:?}" "${BEADHUB_PROJECT:?}" "${BEADHUB_ALIAS:?}"
END=$(( $(date +%s) + ${NIGHT_HOURS:-8} * 3600 ))
# Defaults match the image. Tests point these at a scratch tree.
NIGHT_ROOT=${NIGHT_ROOT:-/opt/night}
WS=${NIGHT_WORKSPACE:-/home/agent/workspace}
PROMPT_SRC=${NIGHT_PROMPT_SRC:-$NIGHT_ROOT/trusted/night/NIGHT_PROMPT.md}
ALLOW=${NIGHT_ALLOWLIST:-$NIGHT_ROOT/trusted/night/approved-beads.txt}
AGENT_RUN=${NIGHT_AGENT_RUN:-$NIGHT_ROOT/agents/run-agent.sh}
READY_PY=${NIGHT_READY_PY:-$NIGHT_ROOT/allowlist_ready.py}
TRUSTED=${NIGHT_TRUSTED:-$NIGHT_ROOT/trusted}

log() { echo "[$(date +%H:%M:%S) $BEADHUB_ALIAS] $*"; }

LOOP_DIR=$(cd "$(dirname "$0")" && pwd)
if [ -x "$LOOP_DIR/../scripts/coord.sh" ]; then
  COORD_SH=$LOOP_DIR/../scripts/coord.sh
elif [ -x "$LOOP_DIR/scripts/coord.sh" ]; then
  COORD_SH=$LOOP_DIR/scripts/coord.sh
else
  COORD_SH=
fi

cd "$WS" || exit 1
n=0
while [ "$(date +%s)" -lt "$END" ]; do
  n=$((n + 1))
  git fetch --quiet origin
  git switch --quiet night && git reset --quiet --hard origin/night && git clean -fdq
  # git clean removes untracked logs. Recreate the directory after it.
  mkdir -p agent_logs
  # Instructions the model reads first are the image copies, over the branch.
  for trusted in AGENTS.md GEMINI.md GROK.md CONVENTIONS.md devin.md CLAUDE.md; do
    if [ -f "$TRUSTED/$trusted" ]; then
      cp -f "$TRUSTED/$trusted" "$WS/$trusted"
    fi
  done
  # coord.sh uses BeadHub when it is healthy and bd in git when it is not.
  if [ -n "$COORD_SH" ]; then
    COORD_ROOT=$WS COORD_ALIAS=$BEADHUB_ALIAS bash "$COORD_SH" pull >/dev/null 2>&1 || log "WARN: dolt pull failed"
  else
    bdh dolt pull >/dev/null 2>&1 || log "WARN: dolt pull failed"
  fi

  prompt=$(mktemp)
  cat "$PROMPT_SRC" >"$prompt"
  printf '\n%s\n' "You may claim only these bead ids (baked into the image; the night-ok label is not enough):" >>"$prompt"
  grep -vE '^[[:space:]]*(#|$)' "$ALLOW" >>"$prompt" || true

  # Docker: the proxy holds the real secrets and the model only sees placeholders.
  # Computer: there is no proxy, so the CLI keeps its own key. Never print those values.
  # BEADHUB_API_KEY is only for registration and must not stay set for later bdh calls.
  if [ "${NIGHT_RUNTIME:-docker}" != "computer" ]; then
    if [ -n "${GH_TOKEN:-}" ] && [ "$GH_TOKEN" != "local-proxy-placeholder" ]; then
      export GH_TOKEN=local-proxy-placeholder
    fi
    for secret_var in ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN OPENAI_API_KEY GEMINI_API_KEY GOOGLE_API_KEY XAI_API_KEY; do
      if [ -n "${!secret_var:-}" ] && [ "${!secret_var}" != "local-proxy-placeholder" ]; then
        unset "$secret_var"
      fi
    done
  fi
  unset BEADHUB_API_KEY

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
      if [ -n "$COORD_SH" ]; then
        COORD_ROOT=$WS COORD_ALIAS=$BEADHUB_ALIAS bash "$COORD_SH" mail-send "${NIGHT_ALERT_ALIAS:-__COORDINATOR__}" "$BEADHUB_ALIAS stopped: 3 sessions in a row did no work" >/dev/null 2>&1 || true
      else
        bdh :aweb mail send "${NIGHT_ALERT_ALIAS:-__COORDINATOR__}" "$BEADHUB_ALIAS stopped: 3 sessions in a row did no work" >/dev/null 2>&1 || true
      fi
      break
    fi
  else
    short=0
  fi

  ready=$(mktemp)
  if [ -n "$COORD_SH" ]; then
    COORD_ROOT=$WS COORD_ALIAS=$BEADHUB_ALIAS bash "$COORD_SH" ready --json >"$ready" 2>/dev/null || true
  else
    bdh ready --json >"$ready" 2>/dev/null || true
  fi
  if ! python3 "$READY_PY" "$ALLOW" "$ready"; then
    log "no allowlisted beads ready; stopping"
    rm -f "$ready"
    break
  fi
  rm -f "$ready"
  sleep "${NIGHT_SLEEP:-10}"
done
log "done"
