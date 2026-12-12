#!/usr/bin/env bash
# Headless Cursor CLI. --print and --force are the pair documented for unattended runs
# (Cursor CLI headless docs: print mode plus --force). The binary is `agent`, with
# `cursor-agent` as a fallback name used by some installs.
# TODO: egress hosts are not listed in night/allowlists/cursor.txt. A dry run must record
# the hostnames before they are added. Until then the model API is blocked on purpose.
# TODO: no documented per-run spend flag. SESSION_TIMEOUT is the wall-clock cap.
set -euo pipefail
prompt_file=${1:?}
if command -v agent >/dev/null 2>&1; then
  bin=agent
elif command -v cursor-agent >/dev/null 2>&1; then
  bin=cursor-agent
else
  echo "ERROR: Cursor CLI is not installed (expected agent or cursor-agent)" >&2
  exit 127
fi
exec "$bin" --print --force "$(cat "$prompt_file")"
