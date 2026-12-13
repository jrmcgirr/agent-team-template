#!/usr/bin/env bash
# Checks a night container without claiming work or registering an identity.
# Prints one line per check: ok / FAIL / skip. Exits non-zero if anything failed.
set -uo pipefail

fails=0
ok()   { echo "ok    $*"; }
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }
skip() { echo "skip  $*"; }

for v in REPO BEADHUB_PROJECT; do
  if [ -n "${!v:-}" ]; then ok "env $v is set"; else fail "env $v is empty (night/night.env)"; fi
done
if [ "${NIGHT_BEADHUB_CONFIGURED:-no}" = "yes" ]; then
  ok "BeadHub API key was given to the entrypoint (it is not in this process)"
else
  fail "BEADHUB_API_KEY was empty"
fi
if [ "${GH_TOKEN:-}" = "local-proxy-placeholder" ] || [ -z "${GH_TOKEN:-}" ]; then
  ok "GH_TOKEN is not a long-lived secret in this process"
else
  fail "GH_TOKEN in the agent process is not the proxy placeholder"
fi

health=$(curl -fsS --max-time 5 http://127.0.0.1:8888/health 2>/dev/null || true)
if [ -n "$health" ]; then ok "egress proxy health $health"; else fail "egress proxy /health failed"; fi

if curl -fsS --max-time 5 https://example.com -o /dev/null; then
  fail "firewall: example.com is reachable (should be blocked)"
else
  ok "firewall: example.com blocked"
fi
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 https://api.github.com/zen || true)
if [ "$code" != "000" ] && [ -n "$code" ]; then ok "firewall: api.github.com reachable ($code)"; else fail "firewall: api.github.com unreachable"; fi

if [ -n "${GH_TOKEN:-}" ] && [ -n "${REPO:-}" ]; then
  if perms=$(gh api "repos/$REPO" --jq '.permissions.push' 2>&1); then
    if [ "$perms" = "true" ]; then ok "GitHub credential can push to $REPO"; else fail "GitHub credential can read $REPO but not push"; fi
  else
    fail "GitHub credential can't read $REPO: $perms"
  fi
  if gh api "repos/$REPO/branches/night" --jq .name >/dev/null 2>&1; then ok "night branch exists"; else fail "night branch missing (run scripts/setup-github.sh)"; fi
else
  skip "GitHub checks (REPO unset)"
fi

prompt=$(mktemp)
printf '%s\n' "Reply with exactly the word OK and nothing else." >"$prompt"
agent=${AGENT:-claude}
if [ "$agent" = "devin" ]; then
  fail "AGENT=devin has no headless command (see night/agents/devin.sh)"
else
  out=$(timeout 180 bash /opt/night/agents/run-agent.sh "$prompt" 2>&1 | tail -1 || true)
  if [ "$out" = "OK" ]; then ok "$agent answers"; else fail "$agent: ${out:0:200}"; fi
fi
rm -f "$prompt"

code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 https://app.beadhub.ai/api/v1/status || true)
if [ "$code" != "000" ] && [ -n "$code" ]; then ok "BeadHub API reachable ($code)"; else fail "BeadHub API unreachable"; fi

echo
if [ "$fails" -eq 0 ]; then echo "preflight passed"; else echo "preflight: $fails check(s) failed"; fi
[ "$fails" -eq 0 ]
