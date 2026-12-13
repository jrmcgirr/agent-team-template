#!/usr/bin/env bash
# Undo the docs and hooks that `bdh :init` injects.
# The injected block tells agents to obey mail and chat. The raw `bdh :notify`
# hook delivers that text with no trust boundary. scripts/hooks/notify-untrusted.sh
# is the only notify hook this repo allows.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/repair-bdh-init.py "$@"
