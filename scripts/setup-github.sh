#!/usr/bin/env bash
# GitHub setup for a project made from this template. James (a repo admin) runs it.
# It does not create tokens, apps, or bot accounts.
#
#   scripts/setup-github.sh --dry-run
#   scripts/setup-github.sh [teammate-github-login ...]
#
# What it changes when not a dry run:
# - deletes classic branch protection on main if one is left over (the old rule
#   asked for zero approving reviews)
# - installs two rulesets (see scripts/github_rulesets.py):
#     main:  pull request, at least 1 approval, code owner review, status check
#            "test", no force-push, no deletion, no bypass actors
#     night: pull request, code owner review, same status check, no force-push,
#            no deletion. Zero blanket approvals so the night bot can merge
#            feature work; it cannot approve its own review of a protected path
# - creates the night branch from main
# - deletes head branches after merge
# - invites each login as a collaborator with push (not admin)
#
# Before the first night run, also:
# - create a machine user or a GitHub App that is NOT a code owner (CODEOWNERS
#   is the human owner). Fine-grained contents: write, pull requests: write,
#   actions: read, metadata: read. No administration, no bypass.
# - prefer a GitHub App installation token (night/entrypoint.sh refreshes it)
#   over a long-lived PAT. See night/night.env.example.
# Protecting a private repo needs GitHub Pro, Team, or an organization plan.
set -euo pipefail
cd "$(dirname "$0")/.."

dry=0
if [ "${1:-}" = "--dry-run" ]; then
  dry=1
  shift
fi

python3 scripts/github_rulesets.py print

if [ "$dry" -eq 1 ]; then
  echo "dry-run: rulesets above were not sent to GitHub"
  exit 0
fi

repo=$(gh repo view --json nameWithOwner -q .nameWithOwner)
echo "repo $repo"

if gh api -X DELETE "repos/$repo/branches/main/protection" >/dev/null 2>&1; then
  echo "ok     removed classic branch protection on main"
else
  echo "ok     no classic branch protection on main"
fi

python3 scripts/github_rulesets.py apply "$repo"

if gh api "repos/$repo/branches/night" >/dev/null 2>&1; then
  echo "ok     night branch already exists"
else
  sha=$(gh api "repos/$repo/git/ref/heads/main" -q .object.sha)
  gh api "repos/$repo/git/refs" -f ref=refs/heads/night -f sha="$sha" >/dev/null
  echo "ok     night branch created at ${sha:0:7}"
fi

gh repo edit "$repo" --delete-branch-on-merge >/dev/null
echo "ok     head branches are deleted after merge"

for login in "$@"; do
  gh api -X PUT "repos/$repo/collaborators/$login" -f permission=push >/dev/null
  echo "ok     invited $login (push, not admin)"
done

echo "Rulesets are installed. Confirm in the GitHub UI that the night bot is not a bypass actor and not a code owner."
