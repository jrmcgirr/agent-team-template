#!/usr/bin/env bash
# Headless Claude Code. Flags from https://code.claude.com/docs/en/cli-reference (print mode):
#   -p, --dangerously-skip-permissions, --max-turns, --max-budget-usd
# --max-budget-usd is a client-side estimate and can overshoot. Set a spend limit
# on the Anthropic workspace as well. Defaults: 30 turns, 2 USD per session.
set -euo pipefail
prompt_file=${1:?}
exec claude \
  --dangerously-skip-permissions \
  --max-turns "${NIGHT_MAX_TURNS:-30}" \
  --max-budget-usd "${NIGHT_MAX_BUDGET_USD:-2}" \
  -p "$(cat "$prompt_file")"
