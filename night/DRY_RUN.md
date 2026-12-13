# Night dry run (bead `__BEAD_NIGHT_DRY_RUN__`)

One night container, one small bead (`__BEAD_NIGHT_TEST__`), end to end. About an hour,
mostly waiting. Do it after the team dry run, a day or two before the first real night.

## 1. Get three credentials (15 min)

Put them in `night/night.env` (copy `night/night.env.example`; the real file is gitignored).

**GitHub credential**, as a machine user or a GitHub App that is **not** a code owner
and **not** on the ruleset bypass list. A personal token on your own login is the
wrong identity: you could not approve the bot's pull requests, and an agent using
your login could merge as you. `scripts/setup-github.sh` (run by a repo admin, not
by the bot) is what actually blocks `main`. Until that ruleset is installed, a
contents+pull-request token **can** change `main`. After it is installed:

- `main` needs a pull request, at least one approval, a code-owner review on
  protected paths, and a green `test` check. Force-push and deletion are blocked.
  The bot cannot approve its own pull request.
- `night` needs a pull request and a code-owner review when the diff touches a
  protected path (`scripts/protected-paths.txt`, `CODEOWNERS`). Feature work can
  still merge with no extra approval. Force-push and deletion are blocked.

Prefer a GitHub App. The container refreshes an installation token (about an hour)
inside the proxy. A fine-grained PAT also works: repository `__REPO__` only,
**Contents: read and write**, **Pull requests: read and write**, **Actions: read**.
No Administration permission. Expiration: 7 days if you use a PAT.

The agent process does not see this secret. The entrypoint hands it to the egress
proxy and starts the agent with a placeholder.

**Model credential** for `AGENT` (default `claude`). Set one key in `night/night.env`.
The proxy keeps it. Claude also gets `--max-turns` (default 30) and
`--max-budget-usd` (default 2) per session. That budget is a client-side estimate
and can overshoot, so put a spend limit on the provider account as well. Other
agents are capped by `SESSION_TIMEOUT` and that provider limit; their adapters do
not invent a max-turns flag when the CLI docs do not list one.

- Claude: `ANTHROPIC_API_KEY` on a Console workspace with a spend limit, or
  `CLAUDE_CODE_OAUTH_TOKEN` from `claude setup-token` (counts against the plan).
- Codex: `OPENAI_API_KEY`. Gemini: `GEMINI_API_KEY`. Grok: `XAI_API_KEY`.
  Aider uses whichever of those its model needs.

**`BEADHUB_API_KEY`**: this is the open question the dry run answers. Look in the
BeadHub dashboard (project `__PROJECT__`) for an API key that can register new
workspaces. If there isn't one, ask in BeadHub's project or issues how scripted agents
should authenticate.

## 2. Preflight (5 min, no work done, no identity created)

```bash
night/launch.sh preflight
```

It builds the image from this checkout (the prompt, allowlist, hooks, and guards
are copied in then), turns on the firewall, and checks each item with one line
(`ok` / `FAIL` / `skip`): the agent process does not hold the real tokens; the
proxy is up; `example.com` is blocked; GitHub answers through the proxy; the
credential can push and sees the `night` branch; the selected agent answers `OK`.
Fix every `FAIL` before going on. Launch from a clean `main` commit. The image
trusts the files in that checkout, not whatever `night` happens to contain.

## 3. Bring `night` up to date

The `night` branch only moves when you move it. Before every night run:

```bash
git fetch origin
git log --oneline origin/main..origin/night   # must be empty: no unreviewed night work left
git push origin origin/main:refs/heads/night  # fast-forward night to main
```

## 3b. Clear stale claims

A container that stopped mid-bead leaves the bead assigned to its old alias, and new
agents won't take over another agent's claim. Before every night run, check `bdh :status`
and `bdh list --status=in_progress` for `night-*` holders, and release each one:

```bash
bdh update <id> --assignee "" --status open --force && bdh dolt push   # --force: only for abandoned claims (container stopped)
```

`night/NIGHT_PROMPT.md`, `AGENTS.md`, the allowlist, and the loop are read from the
image, which `launch.sh` builds from this checkout. Editing them on the `night`
branch does not change a running container, and merging those paths into `night`
requires a code-owner review. Fast-forward `night` from `main` (step 3) and launch
from that same `main` commit so the image and the branch start aligned.

Each run registers new aliases like `night-1-1106-1626` (month, day, then UTC time),
because BeadHub won't reuse an alias.

## 4. Run one agent (20–40 min)

```bash
night/launch.sh 1
night/launch.sh logs night-1      # loop log; per-session logs are inside the container
```

Watch for these, in order:

| Step | Where to see it |
|---|---|
| Firewall on | first line of the log: `firewall: on (...)` |
| `bd bootstrap` and `bdh :init` succeed without prompts | log; `night-1` shows in `bdh :status` |
| Claims `__BEAD_NIGHT_TEST__` | `bdh :status` / `bdh show __BEAD_NIGHT_TEST__` |
| Opens a PR into `night` | `gh pr list --base night` |
| CI green, merged at the tested commit | `gh pr view <n>` |
| Bead closed | `bdh show __BEAD_NIGHT_TEST__` |
| Loop stops: "no night-ok beads ready; stopping" | log; the container exits |

Kill switch at any point: `night/launch.sh stop`.

## 5. Pass criteria (from the bead)

- PR merged into `night` by `night-1`, `__BEAD_NIGHT_TEST__` closed, loop stopped by itself
- `git fsck` clean in your clone after `git fetch`
- Note: wall time for the bead, and its cost (Console usage, or `/usage` for a subscription)

Then review `git diff origin/main origin/night`. If it's good, merge `night` into
`main` by PR, pinned to the commit you reviewed. That's the morning handback, rehearsed.

## If something fails

| Symptom | Likely cause |
|---|---|
| `firewall check failed` at start | Docker didn't get `NET_ADMIN`/`NET_RAW`; use `night/launch.sh`, not plain `docker run` |
| A domain the agent needs is blocked | add the hostname to `night/allowlists/` for that `AGENT` and rebuild. Do not open DNS or GitHub's whole IP range. |
| `bdh :init` prompts or fails | wrong `BEADHUB_API_KEY`, or the alias is taken (launch.sh adds a run id) |
| Sessions end within seconds: "claim rejected" | a stale claim from an old alias; see 3b. The loop stops after 3 such sessions |
| `sync failed (403)` in session logs | `BEADHUB_API_KEY` still set after init; `loop.sh` unsets it |
| `bd bootstrap` fails over HTTPS | the `insteadOf` rewrite in `loop.sh` didn't apply to Dolt's git remote; note the error |
| `gh pr merge` refused | the token is missing Pull requests: write, or the PR's head moved after testing |
| Container exits immediately | `night/launch.sh logs night-1`; usually a missing env var |

Emergency only: `NIGHT_FIREWALL=off` in `night.env` turns the firewall off, so you can
tell whether it's the cause. Don't leave it off for a real night.

## Sizing the real night

Each container gets 2 CPUs and 4 GB (`night/launch.sh`). Pick the agent count from what
Docker Desktop has, leaving about 1 CPU and 2 GB spare:

| Docker Desktop allocation | Night agents |
|---|---|
| 8 CPUs / 16 GB | 3 |
| 14 CPUs / 28 GB | 6 |

The other limit is cost and rate limits, not hardware: multiply the dry run's cost per
bead by the beads you expect overnight.
