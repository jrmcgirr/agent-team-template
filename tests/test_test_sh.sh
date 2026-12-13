#!/usr/bin/env bash
# scripts/test.sh fails closed, refuses an unlocked npm install, and survives spaces.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

if TEST_ROOT="$tmp" bash scripts/test.sh full >"$tmp/empty.out" 2>"$tmp/empty.err"; then
  echo "ERROR: empty tree exited 0"
  exit 1
fi
grep -q 'ERROR: no test suites found' "$tmp/empty.out"

mkdir -p "$tmp/pkg"
printf '%s\n' '{"name":"pkg","scripts":{"test":"true"}}' >"$tmp/pkg/package.json"
if TEST_ROOT="$tmp" bash scripts/test.sh full >"$tmp/nolock.out" 2>"$tmp/nolock.err"; then
  echo "ERROR: missing lockfile exited 0"
  exit 1
fi
grep -q 'no package-lock.json' "$tmp/nolock.out"

rm -rf "$tmp/pkg"
mkdir -p "$tmp/bin" "$tmp/my project"
printf '%s\n' '[project]' >"$tmp/my project/pyproject.toml"
cat >"$tmp/bin/uv" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$UV_LOG"
exit 0
EOF
chmod 755 "$tmp/bin/uv"
UV_LOG=$tmp/uv.log PATH="$tmp/bin:$PATH" TEST_ROOT="$tmp" bash scripts/test.sh fast >"$tmp/space.out"
grep -q -- '--frozen' "$tmp/uv.log"
grep -q 'my project' "$tmp/space.out"

rm -rf "$tmp/my project" "${tmp:?}/bin"
mkdir -p "$tmp/js" "$tmp/bin"
printf '%s\n' '{"name":"js","scripts":{"test":"true"}}' >"$tmp/js/package.json"
printf '%s\n' '{"name":"js","lockfileVersion":3,"packages":{}}' >"$tmp/js/package-lock.json"
cat >"$tmp/bin/npm" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$NPM_LOG"
exit 1
EOF
chmod 755 "$tmp/bin/npm"
if NPM_LOG=$tmp/npm.log PATH="$tmp/bin:$PATH" TEST_ROOT="$tmp" bash scripts/test.sh full >"$tmp/npm.out" 2>"$tmp/npm.err"; then
  echo "ERROR: failing npm install exited 0"
  exit 1
fi
grep -q 'ERROR: install failed' "$tmp/npm.out"
grep -q -- '--ignore-scripts' "$tmp/npm.log"
echo "ok     test.sh fail closed"
