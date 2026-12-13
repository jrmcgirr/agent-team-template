# Agent team template

A starting repo for a few people, each running several coding agents, building one
project together. Claude Code, Codex, Gemini CLI, Grok, Cursor, Aider, and Devin can
share one backlog. The agents talk to each other through
[BeadHub](https://app.beadhub.ai) (`bdh`, a coordination layer over
[Beads](https://github.com/gastownhall/beads) `bd`), and an optional overnight swarm of
sandboxed agents keeps working while the humans sleep.

Once your project's kickoff runs, its `/kickoff` skill replaces this README with your own.

## What's in it

| Path | What it does |
|---|---|
| `AGENTS.md` | Team rules every agent reads. `CLAUDE.md`, `GEMINI.md`, `GROK.md`, `devin.md`, `CONVENTIONS.md` are shims |
| `policy/` | Role playbooks (coordinator, developer, backend, frontend, reviewer, tester, sentry) pushed to BeadHub by `scripts/apply-policy.sh` |
| `ONBOARDING.md` | Teammate setup in about 15 minutes, plus the team dry-run checklist |
| `kickoff/`, `.claude/skills/kickoff/` | Hour-0 kit: humans fill in `BRIEF.md`, the coordinator runs `/kickoff` to draft `DEMO.md`, `ARCHITECTURE.md`, `contracts/` and a validated backlog |
| `scripts/beads-from-json.py` | Turns a backlog JSON file into beads with lanes, priorities and dependencies |
| `scripts/test.sh`, `Makefile` | `make test` / `make test-fast` find and run every Python, JS and shell suite, with short agent-friendly output |
| `.github/workflows/ci.yml` | CI runs `make test` on every PR and on `main` and `night` |
| `night/` | Overnight swarm: one image, `AGENT=claude` (or codex, gemini, grok, aider, cursor). A proxy holds credentials. Protected paths need a human review before they land on `night` |
| `PROGRESS.md`, `contracts/` | The running log, and the shared interfaces only the coordinator edits |

## Start a new project

You need `gh`, `bd` 1.3.4 and `bdh` 0.12.3 (install commands in `ONBOARDING.md` step 1).

1. On GitHub, click **Use this template** and create the new repo (private is fine). Then
   clone it and run the setup from the clone:

   ```bash
   gh repo create <owner>/<name> --private --template <this-template-repo> --clone
   cd <name>
   scripts/new-project.sh --lead "<Your Name>"   # optional: --project <slug> --coordinator <alias>
   ```

   It fills in the repo, project, lead and coordinator names, creates the beads database
   with `bd init`, seeds 8 starter beads (onboarding, the two dry runs, the night test bead,
   skeleton, kickoff, deploy, demo) and commits. It pushes nothing.

2. Push, then set up GitHub:

   ```bash
   git push origin main
   bd dolt push
   scripts/setup-github.sh <teammate-login> ...   # protects main, creates night, invites teammates
   ```

3. In BeadHub (https://app.beadhub.ai), make sure a project with the same slug as
   `--project` (the repo name by default) exists, and invite your teammates to it.

4. Register the coordinator in this clone and push the role playbooks:

   ```bash
   bdh :init --project <slug> --alias alice --role coordinator --human "<Your Name>"   # or your --coordinator alias
   scripts/apply-policy.sh
   bdh :policy   # check the roles are there
   ```

5. Send teammates `ONBOARDING.md`. Then run the team dry run (`ONBOARDING.md` step 6) and,
   if you'll use the overnight swarm, the night dry run (`night/DRY_RUN.md`).

6. When the work starts: fill in `kickoff/BRIEF.md` and run `/kickoff` in the coordinator's
   session (any agent that can read `AGENTS.md`).

## Bring your own agent

`AGENTS.md` is the only copy of the team rules. Each product has a short shim and, for the night swarm, an adapter in `night/agents/` plus the API hosts in `night/allowlists/`. The bead loop (`bdh update <id> --claim`, a branch, a pull request, a human merge, `bdh close`) is the same for every agent. Guards that do not depend on the product are `hooks/`, the GitHub rulesets from `scripts/setup-github.sh`, and the night container. `agents/README.md` is the index, including where a headless command is still a TODO.

GitHub setup is a script you run. This repo does not change branch protection or rulesets by itself.

After `bdh :init`, run `unset BEADHUB_API_KEY` and `scripts/repair-bdh-init.sh`. Init injects a block that tells agents to obey notifications, and a raw `bdh :notify` hook. The repair script removes both. A key left in the environment makes later `bdh` calls 403 and fall back to a local-only store.

`scripts/apply-policy.sh` re-reads `bdh :policy` after it writes. BeadHub has returned HTTP 500 `creating policy version` while still printing `Added role`. If the stored playbooks do not match `policy/`, the script exits non-zero. Re-run it when the server is healthy; do not treat the `Added role` line as proof the role was saved.

## Solo owner and this template's CODEOWNERS

`CODEOWNERS` in this template is `@__REPO_OWNER__`. That is not a GitHub login until `scripts/new-project.sh` replaces it, so on the template repo itself the owner is unresolvable. A ruleset that requires one approval plus code-owner review also means a solo owner cannot approve a pull request they opened.

For a real project, `new-project.sh` fills the owner, and a second person (or a second account that is not the PR author) approves. For a toy or solo repo, the other option is to edit the ruleset so required approvals are 0 and code-owner review is off. The tradeoff is that an agent using the owner's token is then stopped only by the local git hooks and command guards, not by GitHub.

## Changing the template

Edit this repo directly. Keep anything project-specific out: use the `__REPO__`,
`__PROJECT__`, `__LEAD__`, `__COORDINATOR__` and `__BEAD_*__` placeholders that
`scripts/new-project.sh` fills in, and add new ones to that script and to
`tests/test_template_setup.sh`.
