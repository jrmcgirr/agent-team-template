#!/usr/bin/env bash
# Headless Aider. Flags from https://aider.chat/docs/scripting.html :
#   --message-file, --yes, --no-auto-commits, --no-stream
# The key stays in the proxy; the process gets a placeholder via the environment, not --api-key
# (a command-line key would show up in the process list).
# No documented per-run turn cap. SESSION_TIMEOUT and the provider spend limit are the caps.
set -euo pipefail
prompt_file=${1:?}
exec aider --message-file "$prompt_file" --yes --no-auto-commits --no-stream
