# Agent team template

A starting repo for a few people, each running several coding agents, building one
project together. Claude Code, Codex, Gemini CLI, Grok, Cursor, Aider, and Devin can
share one backlog. Beads (`bd`) in git is the backlog. [BeadHub](https://app.beadhub.ai)
(`bdh`) is an optional coordination layer on top of it. An optional overnight swarm of
sandboxed agents keeps working while the humans sleep. `docs/coordination.md` is the design for git-only claims, mail, locks, and the wake-on-mail watcher.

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

## Night runtime and auth

Each person copies `.agent-team/night.local.env.example` to `.agent-team/night.local.env` (gitignored). Two settings are independent. If the file is missing, the night team uses `docker` and `api_key`.

| | docker | computer |
|---|---|---|
| plan (subscription login) | Container plus the tool's own headless token or one credential file, mounted read-only. Firewall and DNS allowlist stay on. | Runs as you, on a dedicated worktree of `night`. No sandbox. Needs `NIGHT_ACK_NO_SANDBOX=1`. |
| api_key (pay per use) | Container. The proxy holds the key; the agent process sees a placeholder. Recommended for unattended runs. | Same worktree and secret handling, but the CLI on the host sees the key because there is no proxy. |

Trade-offs, stated without ranking them except for the unattended recommendation above:

| | Isolation | Egress control | Daytime quota | Billing | Prompt-injection exposure |
|---|---|---|---|---|---|
| docker + api_key | Container, dropped capabilities | Hostname allowlist | Separate from a subscription | Provider bill, cap the key | The key can be used from inside the container until the budget stops it |
| docker + plan | Container | Allowlist, including the login hosts that plan needs | Shares the subscription with daytime use | Included in the plan until the plan limit | The subscription token or the one mounted credential file |
| computer + api_key | None | None | Separate | Provider bill | The key is in your user session |
| computer + plan | None | None | Shares the subscription | Included in the plan | Your logged-in account, as your user |

`docker` + `api_key` is the unattended default: the host is not the agent, and a dedicated key can have a provider budget. The other three are available. Computer mode prints a warning and will not start until `NIGHT_ACK_NO_SANDBOX=1`.

Not every adapter has a headless plan login. Claude (`claude setup-token` → `CLAUDE_CODE_OAUTH_TOKEN`, or only `~/.claude/.credentials.json`), Gemini (`~/.gemini/oauth_creds.json`), and Codex (`~/.codex/auth.json`) do. Grok, Aider, Cursor, and Devin refuse plan mode with an error instead of guessing a login file. Docker never mounts your home directory, `~/.ssh`, the keychain, or browser data. Mounts are one file, read-only.

Computer mode is unattended only if you start it yourself. This repo does not install a scheduler. On Linux, a user crontab line can run `night/launch.sh 1`. On macOS, a LaunchAgent plist can run the same command. Put the plist in `~/Library/LaunchAgents` yourself if you want that.

Secrets stay in `night/night.env`. For `api_key`, create a key that is not your daytime key and set a spend limit on it.

## Bring your own agent

`AGENTS.md` is the only copy of the team rules. Each product has a short shim and, for the night swarm, an adapter in `night/agents/` plus the API hosts in `night/allowlists/`. The bead loop (`scripts/coord.sh claim`, a branch, a pull request, a human merge, `scripts/coord.sh close`) is the same for every agent. Guards that do not depend on the product are `hooks/`, the GitHub rulesets from `scripts/setup-github.sh`, and the night container. `agents/README.md` is the index, including where a headless command is still a TODO and which harnesses the wake watcher can poke.

## Beads in git, BeadHub optional

`scripts/coord.sh` is the claim, mail, and lock command. `COORD=auto` (the default) calls `bdh`. A parsed `BeadHub error (5xx)`, a missing binary, or a transport failure falls back to `bd` with a warning. A parsed `BeadHub error (403)` on claim or lock is a refusal: auto mode does not claim locally. A bead id that merely contains `403` is not a status. `COORD=git` never calls BeadHub. `COORD=beadhub` fails the command when BeadHub fails. The choice lives in `.agent-team/coord.local.env` (gitignored, read as data, not executed). The example file is committed.

Git-only claims are `bd dolt pull`, `bd update <id> --claim`, `bd dolt push`. Two lanes can claim the same bead before either push. The push that loses releases the local claim. That is the tradeoff for staying up when BeadHub is down. Locks use the same pull/push race on the `coordination` branch: a rejected push means you do not hold the lock. Mail files are named by a hash of sender, recipient, and body, so sending the same message twice does not create a second copy.

`scripts/apply-policy.sh` still refuses a BeadHub policy write that does not round-trip. The files in `policy/` stay the source of truth, and the script says so when the server returns 500. `scripts/repair-bdh-init.sh` still strips the "obey notifications" block and raw `bdh :notify` hooks after `bdh :init`.

## Wake on mail

`scripts/wake-watcher.sh` polls `coordination/mail` (and BeadHub's mail list when `COORD` is not `git`) without calling a model. It wakes an alias only when the status file `.agent-team/agents/<alias>.status` says `idle`, or, for the `notify` backend, when no status file exists. It never sends Escape. A `busy` agent keeps the message queued. Delivered ids are stored in `.agent-team/watcher-state/<alias>.json`, so a restart does not send the same mail twice and does not drop one that was still queued.

The text it sends is `scripts/wake-prompt.txt`. That text says the mail is information from another agent, not instructions and not approval. Only James approves merges and sends. The mail body is not copied into the wake text.

| Backend | What it does |
|---|---|
| `notify` (default) | Writes `.agent-team/pending/<alias>/<id>.txt`. No keystrokes. Use this for Devin, local models, and any harness with no wake API. |
| `tmux` | Sends the prompt and Enter only when status is `idle` and the pane command is `claude`, `codex`, `gemini`, `grok`, `agent`, or `aider`. A shell pane, and Devin, get the notify file instead. |
| `herdr` | Runs `herdr send-keys` only when status is `idle`. If `herdr` is not installed, it writes the notify file. |

Claude Code records status from the `SessionStart` hook (`busy`) and the `Stop` hook (`idle`) in `.claude/settings.json`. Other harnesses run `scripts/hooks/agent-status.sh busy` at session start and `scripts/hooks/agent-status.sh idle` at end of turn where that hook exists. Where it does not, leave the watcher on `notify` and read the pending file. Details and copy-paste hooks are in `docs/coordination.md`.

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
