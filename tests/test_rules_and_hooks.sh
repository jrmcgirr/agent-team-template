#!/usr/bin/env bash
# Ruleset shape, protected paths vs CODEOWNERS, dnsmasq allowlist, beads hook fail-closed.
set -euo pipefail
cd "$(dirname "$0")/.."

python3 - <<'PY'
import json, pathlib, subprocess, sys
raw = subprocess.check_output(["python3", "scripts/github_rulesets.py", "print"], text=True)
docs = json.loads(raw)
by = {d["name"]: d for d in docs}
main = by["template-protect-main"]
night = by["template-protect-night"]
def pr(doc):
    return next(r for r in doc["rules"] if r["type"] == "pull_request")["parameters"]
assert pr(main)["required_approving_review_count"] == 1, main
assert pr(main)["require_code_owner_review"] is True
assert pr(night)["required_approving_review_count"] == 0
assert pr(night)["require_code_owner_review"] is True
assert main["bypass_actors"] == [] and night["bypass_actors"] == []
assert any(r["type"] == "non_fast_forward" for r in main["rules"])
assert any(r["type"] == "deletion" for r in main["rules"])
text = pathlib.Path("scripts/setup-github.sh").read_text()
assert "required_approving_review_count" not in text or "0" not in pathlib.Path("scripts/github_rulesets.py").read_text().split("required_approving_review_count")[0]
# The old classic protection count of zero must not be the main ruleset.
assert pr(main)["required_approving_review_count"] != 0
PY

python3 - <<'PY'
import pathlib
listed = []
for line in pathlib.Path("scripts/protected-paths.txt").read_text().splitlines():
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    listed.append(line)
owners = pathlib.Path("CODEOWNERS").read_text()
missing = []
for line in listed:
    token = "/" + line if not line.startswith("/") else line
    if token not in owners and ("/" + line) not in owners:
        missing.append(line)
if missing:
    raise SystemExit("ERROR: CODEOWNERS missing " + ", ".join(missing))
PY

out=$(mktemp)
night/write-dnsmasq.sh night/allowlists/common.txt "$out"
grep -q 'server=/github.com/1.1.1.1' "$out"
grep -q 'server=/github.com/8.8.8.8' "$out"
if grep -q 'server=/example.com/' "$out"; then
  echo "ERROR: dnsmasq config forwards a host that is not allowlisted"
  exit 1
fi
rm -f "$out"

if grep -R "continuing without beads" .beads/hooks >/dev/null; then
  echo "ERROR: a beads hook still fails open on timeout"
  exit 1
fi
stub=$(mktemp -d)
cat >"$stub/timeout" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "--version" ]; then
  echo "timeout (GNU coreutils) 9.0"
  exit 0
fi
exit 124
EOF
cat >"$stub/bd" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 755 "$stub/timeout" "$stub/bd"
if PATH="$stub:$PATH" bash .beads/hooks/pre-push >/tmp/beads-hook.err 2>&1; then
  echo "ERROR: beads pre-push exited 0 on timeout"
  exit 1
fi
grep -q "refusing to continue" /tmp/beads-hook.err

bash scripts/sync-team-rules.sh >/dev/null
bash scripts/setup-github.sh --dry-run >/dev/null
echo "ok     rules, code owners, hooks"
