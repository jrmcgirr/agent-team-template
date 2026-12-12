#!/usr/bin/env bash
# Headless Gemini CLI. Flags from the Gemini CLI reference:
#   --approval-mode=yolo and -p / --prompt
# TODO: a workspace Gemini has not marked trusted can refuse the run before the prompt.
# The current reference does not document one flag for that case. If a dry run exits
# for that reason, record the flag that version's --help prints. Do not guess one.
# No per-run spend flag is documented. Set a quota in the Google AI project.
# SESSION_TIMEOUT in the loop is the wall-clock cap.
set -euo pipefail
prompt_file=${1:?}
exec gemini --approval-mode=yolo -p "$(cat "$prompt_file")"
