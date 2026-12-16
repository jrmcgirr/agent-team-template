#!/usr/bin/env bash
# Record idle or busy for the wake watcher. End-of-turn hooks call this with idle.
# Session start hooks call it with busy. Never prints secrets.
set -euo pipefail
state=${1:?usage: agent-status.sh idle|busy}
case "$state" in
  idle|busy) ;;
  *) echo "ERROR: status must be idle or busy" >&2; exit 2 ;;
esac
root=$(cd "$(dirname "$0")/../.." && pwd)
alias_name=${COORD_ALIAS:-${BEADHUB_ALIAS:-${USER:-agent}}}
dir=$root/.agent-team/agents
mkdir -p "$dir"
printf '%s\n' "$state" >"$dir/$alias_name.status"
