#!/usr/bin/env bash
# is_protected <path> — exit 0 when the path is on the human-review list.
# PROTECTED_PATHS may point at another file; the default is beside this script.
set -euo pipefail

is_protected() {
  local p=$1 line file
  file=${PROTECTED_PATHS:-"$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/protected-paths.txt"}
  [ -f "$file" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in
      ''|'#'*) continue ;;
    esac
    case $line in
      */)
        case $p in
          "$line"*|"./$line"*) return 0 ;;
        esac
        ;;
      *)
        if [ "$p" = "$line" ] || [ "$p" = "./$line" ]; then
          return 0
        fi
        ;;
    esac
  done <"$file"
  return 1
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  [ $# -eq 1 ] || { echo "usage: protected-path.sh <path>" >&2; exit 2; }
  if is_protected "$1"; then
    exit 0
  fi
  exit 1
fi
