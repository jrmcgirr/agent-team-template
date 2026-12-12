#!/usr/bin/env bash
# Usage: scripts/test.sh full|fast   (called by `make test` / `make test-fast`)
#
# Finds every Python (pyproject.toml) and JS/TS (package.json) project up to two
# levels deep and runs its tests. Output stays short on purpose so agents can read
# it: one line per suite, and failures as a single greppable "ERROR: ..." line.
# Full output goes to agent_logs/.
#
# fast mode: Python runs `pytest -x -m "not slow"`; JS runs the `test:fast`
# script if package.json has one, else `test`. Mark slow tests to keep fast mode
# under ~2 minutes.
#
# Fail closed: no suites, a missing lockfile, or a failed install is a failure.
# Python uses `uv run --frozen`. JS installs with --ignore-scripts.
# TEST_ROOT, when set, is the tree to scan (tests point it at a fixture).
set -uo pipefail

MODE="${1:-full}"
case "$MODE" in full|fast) ;; *) echo "usage: $0 full|fast" >&2; exit 2 ;; esac

if [ -n "${TEST_ROOT:-}" ]; then
  ROOT=$(cd "$TEST_ROOT" && pwd)
else
  ROOT=$(cd "$(dirname "$0")/.." && pwd)
fi
cd "$ROOT" || exit 1
mkdir -p agent_logs
LOG="$ROOT/agent_logs/test-$MODE-$(date +%Y%m%d-%H%M%S).log"
: >"$LOG"

ran=0
failed=0

run() { # run <name> <dir> <command...>
  local name=$1 dir=$2
  shift 2
  ran=$((ran + 1))
  echo "=== $name ($dir): $*" >>"$LOG"
  if (cd "$dir" && "$@") >>"$LOG" 2>&1; then
    echo "ok     $name ($dir)"
  else
    echo "ERROR: $name failed in $dir; details in ${LOG#"$ROOT"/}"
    failed=$((failed + 1))
  fi
}

# Python (uv). --frozen refuses a tree whose lock is missing or stale.
while IFS= read -r -d '' marker; do
  dir=$(dirname "$marker")
  if [ "$MODE" = fast ]; then
    run pytest "$dir" uv run --frozen pytest -q -x -m "not slow"
  else
    run pytest "$dir" uv run --frozen pytest -q
  fi
done < <(find . -maxdepth 3 -name pyproject.toml -not -path '*/node_modules/*' -not -path './.git/*' \
  -not -path './.beads/*' -not -path './night/*' -print0)

# JS / TS. No lockfile and a failed install are failures. Lifecycle scripts are not run.
while IFS= read -r -d '' marker; do
  dir=$(dirname "$marker")
  ran=$((ran + 1))
  if [ -f "$dir/pnpm-lock.yaml" ]; then
    pm=pnpm
  elif [ -f "$dir/package-lock.json" ]; then
    pm=npm
  else
    echo "ERROR: $dir has package.json but no package-lock.json or pnpm-lock.yaml; refusing to install"
    failed=$((failed + 1))
    continue
  fi
  if [ ! -d "$dir/node_modules" ]; then
    if [ "$pm" = pnpm ]; then
      install=(pnpm install --frozen-lockfile --ignore-scripts)
    else
      install=(npm ci --ignore-scripts)
    fi
    echo "=== install ($dir): ${install[*]}" >>"$LOG"
    if ! (cd "$dir" && "${install[@]}") >>"$LOG" 2>&1; then
      echo "ERROR: install failed in $dir; details in ${LOG#"$ROOT"/}"
      failed=$((failed + 1))
      continue
    fi
  fi
  script="test"
  if [ "$MODE" = fast ] && grep -q '"test:fast"' "$dir/package.json"; then script=test:fast; fi
  echo "=== $pm $script ($dir)" >>"$LOG"
  if (cd "$dir" && "$pm" run "$script") >>"$LOG" 2>&1; then
    echo "ok     $pm $script ($dir)"
  else
    echo "ERROR: $pm $script failed in $dir; details in ${LOG#"$ROOT"/}"
    failed=$((failed + 1))
  fi
done < <(find . -maxdepth 3 -name package.json -not -path '*/node_modules/*' -not -path './.git/*' \
  -not -path './.beads/*' -not -path './night/*' -print0)

if [ -d tests ]; then
  while IFS= read -r -d '' t; do
    [ -x "$t" ] || continue
    run "$(basename "$t")" . "./$t"
  done < <(find tests -maxdepth 1 -name '*.sh' -print0)
fi

if [ "$ran" -eq 0 ]; then
  echo "ERROR: no test suites found (fail closed). Add a project with tests or an executable tests/*.sh."
  exit 1
fi

echo "$ran suite(s), $failed failed"
[ "$failed" -eq 0 ]
