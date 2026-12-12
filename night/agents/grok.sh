#!/usr/bin/env bash
# Headless Grok CLI. Flags from https://docs.grok.com/build/cli/headless-scripting :
#   -p / --single, --always-approve, --no-auto-update
# The docs page does not list --max-turns, so this adapter does not pass one.
# SESSION_TIMEOUT is the wall-clock cap. Set a spend limit on the xAI account (XAI_API_KEY).
set -euo pipefail
prompt_file=${1:?}
exec grok --no-auto-update --always-approve -p "$(cat "$prompt_file")"
