#!/usr/bin/env bash
# Pick the headless command for AGENT. Claude is the default.
# Each adapter only uses flags checked against that CLI's docs; uncertain ones say TODO.
set -euo pipefail
prompt_file=${1:?usage: run-agent.sh <prompt-file>}
agent=${AGENT:-claude}
dir=$(cd "$(dirname "$0")" && pwd)
case $agent in
  claude|codex|gemini|grok|aider|cursor|devin) ;;
  *)
    echo "ERROR: AGENT=$agent is not one of claude, codex, gemini, grok, aider, cursor, devin" >&2
    exit 2
    ;;
esac
exec bash "$dir/$agent.sh" "$prompt_file"
