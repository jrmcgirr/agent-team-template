#!/usr/bin/env python3
"""Repository rulesets James applies with scripts/setup-github.sh.

This does not talk to GitHub unless invoked as `apply`. `print` writes the
ruleset documents as JSON so tests and a dry run can review them.
Night agents are not bypass actors and are not code owners, so they cannot
approve their own pull requests.
"""

from __future__ import annotations

import json
import subprocess
import sys

MAIN_NAME = "template-protect-main"
NIGHT_NAME = "template-protect-night"


def _pull_request(approvals: int) -> dict:
    return {
        "type": "pull_request",
        "parameters": {
            "required_approving_review_count": approvals,
            "dismiss_stale_reviews_on_push": True,
            "require_code_owner_review": True,
            "require_last_push_approval": False,
            "required_review_thread_resolution": False,
            "allowed_merge_methods": ["squash"],
        },
    }


def _status_checks() -> dict:
    return {
        "type": "required_status_checks",
        "parameters": {
            "strict_required_status_checks_policy": False,
            "do_not_enforce_on_create": False,
            "required_status_checks": [{"context": "test"}],
        },
    }


def rulesets() -> list[dict]:
    """main needs one approval plus code owners. night needs code owners on protected paths."""
    common_block = [{"type": "deletion"}, {"type": "non_fast_forward"}]
    return [
        {
            "name": MAIN_NAME,
            "target": "branch",
            "enforcement": "active",
            "bypass_actors": [],
            "conditions": {"ref_name": {"include": ["refs/heads/main"], "exclude": []}},
            "rules": [_pull_request(1), _status_checks(), *common_block],
        },
        {
            "name": NIGHT_NAME,
            "target": "branch",
            "enforcement": "active",
            "bypass_actors": [],
            "conditions": {"ref_name": {"include": ["refs/heads/night"], "exclude": []}},
            # Zero blanket approvals so a night bot can merge feature work into night.
            # require_code_owner_review still blocks protected paths: the bot is not an
            # owner and cannot approve its own pull request.
            "rules": [_pull_request(0), _status_checks(), *common_block],
        },
    ]


def _gh(args: list[str], input_text: str | None = None) -> str:
    result = subprocess.run(
        ["gh", *args],
        input=input_text,
        text=True,
        capture_output=True,
        check=False,
    )
    if result.returncode != 0:
        sys.stderr.write(result.stderr)
        raise SystemExit(result.returncode or 1)
    return result.stdout


def apply(repo: str) -> None:
    existing = json.loads(_gh(["api", f"repos/{repo}/rulesets"]) or "[]")
    by_name = {item.get("name"): item.get("id") for item in existing if isinstance(item, dict)}
    for ruleset in rulesets():
        body = json.dumps(ruleset)
        current = by_name.get(ruleset["name"])
        if current:
            _gh(["api", "-X", "PUT", f"repos/{repo}/rulesets/{current}", "--input", "-"], body)
            print(f"updated ruleset {ruleset['name']}")
        else:
            _gh(["api", "-X", "POST", f"repos/{repo}/rulesets", "--input", "-"], body)
            print(f"created ruleset {ruleset['name']}")


def main(argv: list[str]) -> int:
    if not argv or argv[0] not in {"print", "apply"}:
        print("usage: github_rulesets.py print | apply <owner/repo>", file=sys.stderr)
        return 2
    if argv[0] == "print":
        json.dump(rulesets(), sys.stdout, indent=2)
        sys.stdout.write("\n")
        return 0
    if len(argv) != 2:
        print("usage: github_rulesets.py apply <owner/repo>", file=sys.stderr)
        return 2
    apply(argv[1])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
