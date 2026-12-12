#!/usr/bin/env bash
# Claude, Codex, and Gemini PreToolUse / BeforeTool hook.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
exec python3 "$root/scripts/command_guard.py"
