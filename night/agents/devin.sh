#!/usr/bin/env bash
# TODO: Devin is a hosted product. There is no documented local headless command to run
# inside this container, and this script will not invent one.
# Use Devin on its own service, with the same AGENTS.md rules, git hooks, and GitHub rulesets.
# Do not set AGENT=devin for the night swarm until a headless command exists and is written here.
set -euo pipefail
echo "ERROR: TODO: Devin has no documented local headless CLI. Refusing to guess a command." >&2
exit 2
