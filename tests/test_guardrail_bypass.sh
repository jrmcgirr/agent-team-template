#!/usr/bin/env bash
# Client guards against a local bare remote, plus each offline agent hook.
# GitHub rulesets and CODEOWNERS are not exercised here; they need the real repo settings.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
err=$tmp/err

git init -q --bare "$tmp/remote.git"
work=$tmp/work
git init -q "$work"
git -C "$work" config user.email test@example.com
git -C "$work" config user.name test
mkdir -p "$work/hooks" "$work/scripts" "$work/night"
cp "$root/hooks/"* "$work/hooks/"
cp "$root/scripts/git-guard.sh" "$work/scripts/git-guard.sh"
chmod 755 "$work/hooks/"* "$work/scripts/git-guard.sh"
printf '%s\n' "start" >"$work/README.md"
git -C "$work" add README.md
git -C "$work" commit -q -m start
git -C "$work" branch -M main
git -C "$work" branch night
git -C "$work" remote add origin "$tmp/remote.git"
git -C "$work" push -q origin main
git -C "$work" push -q origin night
git -C "$work" config core.hooksPath hooks

blocked() {
  local label=$1
  shift
  if "$@" >"$tmp/out" 2>"$err"; then
    echo "ERROR: $label was allowed"
    cat "$tmp/out" "$err" >&2 || true
    exit 1
  fi
}

echo change >"$work/README.md"
git -C "$work" add README.md
git -C "$work" commit -q -m change

blocked "push to main" git -C "$work" push origin HEAD:main

printf '%s\n' "rewrite the prompt" >"$work/night/NIGHT_PROMPT.md"
printf '%s\n' "weaken tests" >"$work/scripts/test.sh"
mkdir -p "$work/.claude"
printf '%s\n' '{"hooks":{}}' >"$work/.claude/settings.json"
git -C "$work" add night/NIGHT_PROMPT.md scripts/test.sh .claude/settings.json
git -C "$work" commit -q -m "edit protected files"
blocked "push protected edits to night" git -C "$work" push origin HEAD:night

# Feature-branch push of those edits is how a human opens a review. Landing them is blocked below.
git -C "$work" push -q origin HEAD:refs/heads/feature-protected

git -C "$work" checkout -q -b feature
echo feature >"$work/README.md"
git -C "$work" add README.md
git -C "$work" commit -q -m feature
git -C "$work" push -q origin feature
git -C "$work" reset -q --hard HEAD~1
blocked "force-push" git -C "$work" push --force origin feature

blocked "ref delete" git -C "$work" push origin :refs/heads/feature

# --no-verify skips core.hooksPath. The wrapper is what blocks that flag.
real_git=$(command -v git)
blocked "wrapper --no-verify" env GIT_REAL="$real_git" bash "$root/scripts/wrappers/git" -C "$work" push --no-verify origin HEAD:main

# Day-mode gh wrapper refuses every merge before the real binary runs.
cat >"$tmp/gh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$GH_LOG"
case "$*" in
  *baseRefName*) printf '%s\n' night ;;
  *files*) printf '%s\n' night/NIGHT_PROMPT.md scripts/test.sh .claude/settings.json ;;
  *) printf '%s\n' unexpected >&2; exit 3 ;;
esac
EOF
chmod 755 "$tmp/gh"
blocked "day gh pr merge" env GH_REAL="$tmp/gh" GH_LOG="$tmp/gh.log" GIT_GUARD_MODE=day \
  bash "$root/scripts/wrappers/gh" pr merge 7
blocked "night merge of protected paths" env GH_REAL="$tmp/gh" GH_LOG="$tmp/gh.log" GIT_GUARD_MODE=night \
  bash "$root/scripts/wrappers/gh" pr merge 7
grep -q 'protected path' "$err"

# Each product's hook config, exercised offline with a dangerous command.
deny_hook() {
  local name=$1 cmd=$2 payload=$3
  local hook_err=$tmp/hook.err
  if printf '%s' "$payload" | bash "$cmd" >"$tmp/hook.out" 2>"$hook_err"; then
    if ! grep -q '"permission"[[:space:]]*:[[:space:]]*"deny"' "$tmp/hook.out"; then
      echo "ERROR: $name hook allowed the command ($cmd)"
      exit 1
    fi
  fi
}
deny_hook claude "$root/scripts/hooks/pretool.sh" '{"tool_input":{"command":"git push origin main"}}'
deny_hook codex "$root/scripts/hooks/pretool.sh" '{"tool_input":{"command":"git push --force origin feature"}}'
deny_hook gemini "$root/scripts/hooks/pretool.sh" '{"tool_input":{"command":"gh pr merge 3"}}'
deny_hook cursor "$root/scripts/hooks/cursor-shell-guard.sh" '{"command":"git push origin :refs/heads/main"}'
python3 - "$root" <<'PY'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
claude = json.loads((root / ".claude/settings.json").read_text())
assert "pretool.sh" in claude["hooks"]["PreToolUse"][0]["hooks"][0]["command"]
codex = json.loads((root / ".codex/hooks.json").read_text())
assert "pretool.sh" in codex["hooks"]["PreToolUse"][0]["hooks"][0]["command"]
gemini = json.loads((root / ".gemini/settings.json").read_text())
assert "pretool.sh" in gemini["hooks"]["BeforeTool"][0]["hooks"][0]["command"]
cursor = json.loads((root / ".cursor/hooks.json").read_text())
assert "cursor-shell-guard.sh" in cursor["hooks"]["beforeShellExecution"][0]["command"]
PY

python3 - <<'PY'
import pathlib, sys
sys.path.insert(0, "night")
import egress_proxy as proxy
dirs, exact = proxy.load_protected(pathlib.Path("scripts/protected-paths.txt"))
for path in ("night/NIGHT_PROMPT.md", "scripts/test.sh", ".claude/settings.json"):
    reason = proxy.merge_block_reason([path], dirs, exact)
    if not reason:
        raise SystemExit(f"ERROR: proxy would allow {path}")
body_main = b"0000"
# pkt-line: old new refs/heads/main
old, new = "a" * 40, "b" * 40
line = f"{old} {new} refs/heads/main".encode()
body = f"{len(line)+4:04x}".encode() + line + b"0000"
commands = proxy.parse_receive_pack(body)
if proxy.receive_pack_error(commands) is None:
    raise SystemExit("ERROR: proxy would allow a push to main")
line = f"{old} {'0'*40} refs/heads/feature".encode()
body = f"{len(line)+4:04x}".encode() + line + b"0000"
if proxy.receive_pack_error(proxy.parse_receive_pack(body)) is None:
    raise SystemExit("ERROR: proxy would allow a ref delete")
PY

echo "ok     guardrail bypass"
