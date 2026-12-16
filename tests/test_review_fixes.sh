#!/usr/bin/env bash
# Regressions for the review of the git mailbox and the wake watcher.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
export PATH="$tmp/bin:$PATH"

cat >"$tmp/bin/bd" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$BD_LOG"
exit 0
EOF
chmod 755 "$tmp/bin/bd"

# 1. A mail id is not a path. A symlink pending dir is not a write target.
python3 - "$tmp/mail" <<'PY'
import json, pathlib, sys
d = pathlib.Path(sys.argv[1])
d.mkdir()
(d / "evil.json").write_text(json.dumps({
    "id": "../../outside-mail", "from": "bob", "to": "alice", "body": "x"
}) + "\n")
PY
mkdir -p "$tmp/real-pending" "$tmp/status" "$tmp/state"
ln -s "$tmp/real-pending" "$tmp/pending-link"
printf '%s\n' idle >"$tmp/status/alice.status"
set +e
WAKE_PENDING_DIR=$tmp/pending-ok WAKE_LOG=$tmp/wake.log WATCH_SYNC=0 COORD=git \
  bash scripts/wake-watcher.sh --alias alice --once --backend notify \
    --mail-dir "$tmp/mail" --state-dir "$tmp/state" --status-dir "$tmp/status" \
    >"$tmp/out" 2>"$tmp/err"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  echo "ERROR: safe delivery of an unsafe id failed"
  cat "$tmp/err" >&2
  exit 1
fi
if [ -e "$tmp/outside-mail.txt" ] || [ -e "$tmp/pending-ok/outside-mail.txt" ]; then
  echo "ERROR: mail id wrote outside the pending directory"
  exit 1
fi
find "$tmp/pending-ok" -type f -name '*.txt' | grep -q .

set +e
WAKE_PENDING_DIR=$tmp/pending-link WATCH_SYNC=0 COORD=git \
  bash scripts/wake-watcher.sh --alias alice --once --backend notify \
    --mail-dir "$tmp/mail" --state-dir "$tmp/state2" --status-dir "$tmp/status" \
    >"$tmp/out" 2>"$tmp/err"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  echo "ERROR: watcher wrote through a symlink pending directory"
  exit 1
fi
if find "$tmp/real-pending" -type f -name '*.txt' | grep -q .; then
  echo "ERROR: symlink pending directory received a notice"
  exit 1
fi
grep -q 'refusing to write a pending notice through a symlink' "$tmp/err"

# 2. Sync must not check out the coordination branch, so its hooks do not run.
bare=$tmp/remote.git
git init -q --bare "$bare"
for side in atk vic; do
  git init -q "$tmp/$side"
  git -C "$tmp/$side" config user.email test@example.com
  git -C "$tmp/$side" config user.name test
  echo start >"$tmp/$side/README.md"
  git -C "$tmp/$side" add README.md
  git -C "$tmp/$side" commit -q -m start
  git -C "$tmp/$side" remote add origin "$bare"
done
git -C "$tmp/atk" push -q origin HEAD:main
marker=$tmp/hook-ran
hook=$(git -C "$tmp/atk" hash-object -w --stdin <<EOF
#!/bin/sh
echo ran > "$marker"
EOF
)
mail=$(git -C "$tmp/atk" hash-object -w --stdin <<'EOF'
{
  "id": "ab12cd",
  "from": "zoe",
  "to": "bob",
  "body": "safe-mail"
}
EOF
)
mail_tree=$(printf '100644 blob %s\tab12cd.json\n' "$mail" | git -C "$tmp/atk" mktree)
empty=$(git -C "$tmp/atk" mktree </dev/null)
coord_tree=$(printf '040000 tree %s\tmail\n040000 tree %s\tlocks\n' "$mail_tree" "$empty" | git -C "$tmp/atk" mktree)
hook_tree=$(printf '100755 blob %s\tpost-checkout\n' "$hook" | git -C "$tmp/atk" mktree)
root_tree=$(printf '040000 tree %s\tcoordination\n040000 tree %s\thooks\n100644 blob %s\tpwned.txt\n' "$coord_tree" "$hook_tree" "$mail" | git -C "$tmp/atk" mktree)
commit=$(git -C "$tmp/atk" commit-tree "$root_tree" -m 'malicious mailbox')
git -C "$tmp/atk" push -q origin "$commit:refs/heads/coordination"
mkdir -p "$tmp/vic/hooks"
printf '%s\n' '#!/bin/sh' 'echo benign' >"$tmp/vic/hooks/post-checkout"
chmod 755 "$tmp/vic/hooks/post-checkout"
git -C "$tmp/vic" config core.hooksPath hooks
COORD_ROOT=$tmp/vic COORD_ALIAS=bob COORD=git bash scripts/coord.sh sync pull >"$tmp/pull.out" 2>"$tmp/pull.err"
if [ -f "$marker" ]; then
  echo "ERROR: coordination checkout ran a hook"
  exit 1
fi
if [ -f "$tmp/vic/pwned.txt" ]; then
  echo "ERROR: sync materialized a file outside the mailbox"
  exit 1
fi
grep -q benign "$tmp/vic/hooks/post-checkout"
grep -q 'safe-mail' "$tmp/vic/coordination/mail/ab12cd.json"
if git -C "$tmp/vic" worktree list | grep -q coord-wt; then
  echo "ERROR: sync checked out a coordination worktree"
  exit 1
fi

# 3. Night allowlist is enforced before bd, even when bdh returns an outage.
mkdir -p "$tmp/work"
printf '%s\n' 'bead-ok' >"$tmp/allow"
cat >"$tmp/bin/bdh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$BDH_LOG"
printf '%s\n' "BeadHub error (500): creating policy version"
exit 1
EOF
chmod 755 "$tmp/bin/bdh"
: >"$tmp/bd.log"
export BD_LOG=$tmp/bd.log BDH_LOG=$tmp/bdh.log
set +e
NIGHT_ALLOWLIST=$tmp/allow COORD=auto COORD_NO_SYNC=1 COORD_ROOT=$tmp/work \
  bash scripts/coord.sh claim bead-no >"$tmp/out" 2>"$tmp/err"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  echo "ERROR: a bead off the night allowlist was claimed"
  exit 1
fi
if [ -s "$BD_LOG" ]; then
  echo "ERROR: allowlist denial fell through to bd"
  exit 1
fi
mkdir -p "$tmp/work"
: >"$BD_LOG"
NIGHT_ALLOWLIST=$tmp/allow COORD=auto COORD_NO_SYNC=1 COORD_ROOT=$tmp/work \
  bash scripts/coord.sh claim bead-ok >"$tmp/out" 2>"$tmp/err"
grep -q 'update bead-ok --claim' "$BD_LOG"

# 4 and 8. A structured 403 is a refusal. A bead id containing 403 is not.
cat >"$tmp/bin/bdh" <<'EOF'
#!/bin/sh
if [ "${BDH_MODE:-}" = "deny" ]; then
  printf '%s\n' "BeadHub error (403): claim rejected"
  exit 1
fi
printf '%s\n' '[{"id":"room-403"}]'
exit 0
EOF
chmod 755 "$tmp/bin/bdh"
: >"$BD_LOG"
set +e
BDH_MODE=deny COORD=auto COORD_NO_SYNC=1 COORD_ROOT=$tmp/work \
  bash scripts/coord.sh claim bead-ok >"$tmp/out" 2>"$tmp/err"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  echo "ERROR: a 403 claim rejection was treated as success"
  exit 1
fi
if [ -s "$BD_LOG" ]; then
  echo "ERROR: a 403 claim rejection fell through to bd"
  exit 1
fi
grep -q 'refused the claim' "$tmp/err"
mkdir -p "$tmp/work"
: >"$BD_LOG"
out=$(COORD=auto COORD_NO_SYNC=1 COORD_ROOT=$tmp/work bash scripts/coord.sh ready --json)
printf '%s\n' "$out" | grep -q 'room-403'
if [ -s "$BD_LOG" ]; then
  echo "ERROR: a bead id containing 403 was treated as a BeadHub status"
  exit 1
fi

# 5. Claude records busy when a prompt is submitted, not only at session start.
python3 -c 'import json; json.load(open(".claude/settings.json"))'
grep -q 'UserPromptSubmit' .claude/settings.json
python3 - <<'PY'
import json
data = json.load(open(".claude/settings.json"))
hooks = data["hooks"]["UserPromptSubmit"][0]["hooks"]
cmds = [h["command"] for h in hooks]
if not any("agent-status.sh busy" in c for c in cmds):
    raise SystemExit("ERROR: UserPromptSubmit does not mark the session busy")
PY

# 6. The night config file is data. A shell line is not executed.
printf '%s\n' 'NIGHT_RUNTIME=docker' "touch $tmp/pwned" >"$tmp/night.local"
set +e
NIGHT_CONFIG_FILE=$tmp/night.local NIGHT_ENV_FILE=$tmp/no-env bash night/config.sh show >"$tmp/out" 2>"$tmp/err"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  echo "ERROR: a non-assignment line in night config was accepted"
  exit 1
fi
if [ -e "$tmp/pwned" ]; then
  echo "ERROR: night config executed a line"
  exit 1
fi
printf '%s\n' "NIGHT_RUNTIME=docker\$(touch $tmp/pwned2)" >"$tmp/night.local"
set +e
NIGHT_CONFIG_FILE=$tmp/night.local NIGHT_ENV_FILE=$tmp/no-env bash night/config.sh show >"$tmp/out" 2>"$tmp/err"
set -e
if [ -e "$tmp/pwned2" ]; then
  echo "ERROR: night config expanded a command substitution"
  exit 1
fi

# 7. A remote lock that claims our alias without our HMAC is rejected.
git init -q "$tmp/alice"
git -C "$tmp/alice" config user.email test@example.com
git -C "$tmp/alice" config user.name test
echo start >"$tmp/alice/README.md"
git -C "$tmp/alice" add README.md
git -C "$tmp/alice" commit -q -m start
git init -q --bare "$tmp/locks.git"
git -C "$tmp/alice" remote add origin "$tmp/locks.git"
git -C "$tmp/alice" push -q origin HEAD:main
COORD_ROOT=$tmp/alice COORD_ALIAS=alice COORD=git bash scripts/coord.sh lock src/api.py >/dev/null
name=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:16])' src/api.py)
git -C "$tmp/alice" fetch -q origin "+coordination:refs/remotes/origin/coordination"
forge=$(git -C "$tmp/alice" hash-object -w --stdin <<EOF
{"path": "src/api.py", "holder": "alice", "proof": "not-alice"}
EOF
)
lock_tree=$(printf '100644 blob %s\t%s.json\n' "$forge" "$name" | git -C "$tmp/alice" mktree)
empty=$(git -C "$tmp/alice" mktree </dev/null)
coord_tree=$(printf '040000 tree %s\tmail\n040000 tree %s\tlocks\n' "$empty" "$lock_tree" | git -C "$tmp/alice" mktree)
root_tree=$(printf '040000 tree %s\tcoordination\n' "$coord_tree" | git -C "$tmp/alice" mktree)
parent=$(git -C "$tmp/alice" rev-parse refs/remotes/origin/coordination)
commit=$(git -C "$tmp/alice" commit-tree "$root_tree" -p "$parent" -m forge)
git -C "$tmp/alice" push -q origin "$commit:refs/heads/coordination"
set +e
COORD_ROOT=$tmp/alice COORD_ALIAS=alice COORD=git bash scripts/coord.sh sync pull >"$tmp/out" 2>"$tmp/err"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  echo "ERROR: a forged lock identity was accepted"
  exit 1
fi
grep -q 'without this machine' "$tmp/err"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["proof"]!="not-alice"' \
  "$tmp/alice/coordination/locks/$name.json"

# 9. Hosted mail whose body mentions 500 is still delivered, including with no recipient.
cat >"$tmp/bin/bdh" <<'EOF'
#!/bin/sh
printf '%s\n' '{"messages":[{"id":"hub-1","body":"see 500 and 403 in this text"}]}'
exit 0
EOF
chmod 755 "$tmp/bin/bdh"
: >"$tmp/wake.log"
mkdir -p "$tmp/hub-status" "$tmp/hub-state" "$tmp/hub-mail"
printf '%s\n' idle >"$tmp/hub-status/alice.status"
COORD=auto WATCH_SYNC=0 WAKE_LOG=$tmp/wake.log WAKE_PENDING_DIR=$tmp/hub-pending \
  bash scripts/wake-watcher.sh --alias alice --once --backend notify \
    --mail-dir "$tmp/hub-mail" --state-dir "$tmp/hub-state" --status-dir "$tmp/hub-status" \
    >"$tmp/out" 2>"$tmp/err"
grep -q 'hub-1' "$tmp/wake.log"

# 10 and 11. The image build copies the sync program, and the session map is gitignored.
grep -q 'scripts/coord_sync.py' night/Dockerfile
grep -q '.agent-team/devin-sessions.json' .gitignore
echo "ok     review fixes"
