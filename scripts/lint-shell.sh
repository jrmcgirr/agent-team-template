#!/usr/bin/env bash
# Lint every shell script and hook in the repo.
set -euo pipefail
cd "$(dirname "$0")/.."
files=()
while IFS= read -r -d '' file; do
  files+=("$file")
done < <(find . -type f \
  ! -path './.git/*' \
  ! -path './.beads/hooks/*' \
  \( -name '*.sh' -o -path './hooks/*' -o -path './scripts/wrappers/*' \) \
  -print0)
if [ "${#files[@]}" -eq 0 ]; then
  echo "ERROR: no shell files to check"
  exit 1
fi
shellcheck -x "${files[@]}"
echo "shellcheck: ${#files[@]} files"
