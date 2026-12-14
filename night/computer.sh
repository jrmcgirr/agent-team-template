#!/usr/bin/env bash
# Night team on this machine. No container, no firewall, no DNS allowlist.
# Refuses to start until NIGHT_ACK_NO_SANDBOX=1.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=night/config.sh
source "$root/night/config.sh"
night_load_config

if [ "$NIGHT_RUNTIME" != "computer" ]; then
  echo "ERROR: night/computer.sh is only for NIGHT_RUNTIME=computer" >&2
  exit 1
fi

echo "WARNING: computer mode has no filesystem sandbox and no network allowlist. The night agent runs as your user." >&2
night_auth_ok

if [ "${NIGHT_COMPUTER_DRY:-}" = "1" ]; then
  echo "computer mode acknowledged"
  exit 0
fi

repo_name=$(basename "$root")
count=${1:-1}
case "$count" in
  ''|*[!0-9]*) echo "usage: night/computer.sh <count>" >&2; exit 2 ;;
esac

run_id=$(date +%m%d-%H%M)
mkdir -p "$root/.agent-team"
pidfile=$root/.agent-team/computer.pids
: >"$pidfile"
i=1
while [ "$i" -le "$count" ]; do
  name="night-$i"
  wt="$root/../${repo_name}-${name}"
  if [ ! -d "$wt" ]; then
    git -C "$root" fetch origin
    git -C "$root" worktree add "$wt" origin/night
  fi
  log=$root/.agent-team/${name}.log
  NIGHT_RUNTIME=computer \
    NIGHT_WORKSPACE="$wt" \
    NIGHT_AGENT_RUN="$root/night/agents/run-agent.sh" \
    NIGHT_READY_PY="$root/night/allowlist_ready.py" \
    NIGHT_PROMPT_SRC="$root/night/NIGHT_PROMPT.md" \
    NIGHT_ALLOWLIST="$root/night/approved-beads.txt" \
    NIGHT_TRUSTED="$root" \
    BEADHUB_ALIAS="${name}-$run_id" \
    bash "$root/night/loop.sh" >>"$log" 2>&1 &
  echo $! >>"$pidfile"
  echo "started $name on the host (worktree $wt, log .agent-team/${name}.log)"
  i=$((i + 1))
done
echo "Kill switch: night/launch.sh stop"
