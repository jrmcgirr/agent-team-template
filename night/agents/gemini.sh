#!/usr/bin/env bash
# Headless Gemini CLI.
#   --approval-mode=yolo and -p are in the Gemini CLI reference.
#   --skip-trust is required by Gemini CLI 0.73.0 for an untrusted workspace.
#   Older builds reject that flag, so it is added only when --help lists it.
# The CLI's own default model (gemini-2.5-flash) is retired and returns
# ModelNotFoundError. GEMINI_MODEL overrides the default; gemini-3.5-flash is
# the current flash id the CLI's own "flash" alias resolves to.
# No per-run spend flag is documented. Set a quota in the Google AI project.
# SESSION_TIMEOUT in the loop is the wall-clock cap.
set -euo pipefail
prompt_file=${1:?}
model=${GEMINI_MODEL:-gemini-3.5-flash}
args=(--approval-mode=yolo --model "$model")
if gemini --help 2>&1 | grep -q -- '--skip-trust'; then
  args+=(--skip-trust)
fi
args+=(-p "$(cat "$prompt_file")")
exec gemini "${args[@]}"
