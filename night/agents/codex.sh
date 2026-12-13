#!/usr/bin/env bash
# Headless Codex CLI. Flags from the Codex developer-command docs:
#   codex exec, --yolo (only inside an externally sandboxed runner), --ephemeral
# The night container is that runner. --full-auto is not used; current docs say it was removed.
# No --max-turns flag is documented for Codex, so the loop's SESSION_TIMEOUT is the cap.
# Set an OpenAI project spend limit. API-key auth is the supported path (OPENAI_API_KEY).
# TODO: ChatGPT-subscription login stores a session outside this adapter. Prefer an API key
# so the egress proxy can hold the secret and the agent process only sees a placeholder.
set -euo pipefail
prompt_file=${1:?}
exec codex exec --yolo --ephemeral "$(cat "$prompt_file")"
