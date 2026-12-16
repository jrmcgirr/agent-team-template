# Teammate onboarding (about 15 minutes)

Do this on your own machine before the project starts. You can paste this file into your
agent and have it walk you through, but approve each command yourself.

## 0. Before you start

- Accept the GitHub invite to `__REPO__`.
- Join the BeadHub project `__PROJECT__` at https://app.beadhub.ai (__LEAD__ sends the invite).
- Install the agent you will use (Claude Code, Codex, Gemini CLI, Grok, Cursor, Aider, or another that reads `AGENTS.md`), `gh` (and `gh auth login`), and Docker if you might host the night run.

## 1. Install the tools (pinned to the versions the team tested)

```bash
# Verifies the checksum in scripts/tool-checksums.txt before extracting.
# darwin arm64 is the example; use linux or darwin, and amd64 or arm64.
mkdir -p ~/.local/bin
scripts/verify-tool.sh bd 1.3.4 darwin arm64 ~/.local/bin
scripts/verify-tool.sh bdh 0.12.3 darwin arm64 ~/.local/bin
export PATH="$HOME/.local/bin:$PATH"
bd --version   # expect 1.3.4
```

## 2. Clone and get the shared backlog

```bash
git clone git@github.com:__REPO__.git && cd __REPO_NAME__
bd bootstrap          # pulls the beads database from refs/dolt/data
bd list --status=open # you should see the seeded beads
```

## 3. Register your main workspace

Pick an alias like `<you>-<lane>` (for example `sam-frontend`) and a role:
`backend`, `frontend` or `developer` to build, `tester` to write the tests that make beads
verifiable, `reviewer` to review PRs, or `sentry` to watch CI and stale work on a loop.
`__COORDINATOR__` is the coordinator. See `policy/` for every playbook.

```bash
bdh :init --project __PROJECT__ --alias <you>-<lane> --role <role> --human "<Your Name>"
unset BEADHUB_API_KEY   # a key left set makes later bdh calls 403 and fall back to local-only
scripts/repair-bdh-init.sh   # drop the injected "obey notifications" block and raw notify hook
bdh :status   # you, plus everyone else's agents
bdh :policy   # read your role's playbook
```

This writes `.beadhub` and `.aw/` (both gitignored) and stores your API key in
`~/.config/aw/config.yaml`. Never commit them.

## 4. Extra agents

Every extra agent gets its own worktree, branch and identity:

```bash
bdh :add-worktree <role> --alias <you>-<lane>-2
```

If that fails with permission denied (it sometimes tries `/workspace-<alias>`), use the path from `bdh :add-worktree` help:

```bash
git fetch origin
git worktree add ../__REPO_NAME__-<you>-<lane>-2 origin/main
cd ../__REPO_NAME__-<you>-<lane>-2
bdh :init --project __PROJECT__ --alias <you>-<lane>-2 --role <role> --human "<Your Name>"
unset BEADHUB_API_KEY
scripts/repair-bdh-init.sh
```

Then open your agent in that directory.

## 5. Check it works

- `bdh :status` lists every teammate's agents.
- Send a test mail: `bdh :aweb mail send <someone> "hello from <alias>"`.
- `make test` passes (before the skeleton exists it runs only the shell tests in `tests/`).

Then read `AGENTS.md`. It is the only copy of the team rules. Run `scripts/install-guards.sh` so this clone rejects pushes to `main` and force-pushes.

## Bring your own agent

You do not have to use Claude Code. Codex reads `AGENTS.md` itself. Gemini reads `GEMINI.md`, Grok reads `GROK.md`, Cursor reads `.cursor/rules/team.mdc`, Aider reads `CONVENTIONS.md`, and Devin reads `devin.md`. Each of those files points at `AGENTS.md`. Claim and close beads with `scripts/coord.sh`, in your own worktree and alias. `agents/README.md` lists the night-swarm adapters and how each one is woken. Hooks in this repo block `git push` to `main`, force-push, and `gh pr merge` no matter which agent runs them. A human still merges to `main`.

## Without BeadHub

BeadHub is optional. Copy `.agent-team/coord.local.env.example` to `.agent-team/coord.local.env` and set `COORD=git`. Claims, mail, and locks then use `bd` and the `coordination` branch. Chat and `bdh :escalate` exist only when BeadHub is up. A git-only dry run:

- [ ] **Claims.** On machine A, `scripts/coord.sh claim <id>`. On machine B, `scripts/coord.sh pull`, then `scripts/coord.sh ready` no longer lists it. B's claim of the same id fails or releases itself when the push loses.
- [ ] **Locks.** A runs `scripts/coord.sh lock <path>`. B runs `scripts/coord.sh sync pull`, then B's lock of that path fails. A runs `scripts/coord.sh unlock <path>`.
- [ ] **Mail.** A runs `scripts/coord.sh mail-send <B> "hello"`. B runs `scripts/wake-watcher.sh --alias <B> --once` and reads it with `scripts/coord.sh mail-list`. The wake text does not include the mail body.

Set `COORD=git` on every machine while BeadHub is down. `COORD=auto` on one machine and a healthy BeadHub on another can split a claim across two stores.

## 6. Team dry run (the "Dry run: two machines" bead)

Once two or more teammates are onboarded, run this together on a throwaway branch, with
at least two machines. Tick every item; anything that fails gets fixed before real work.

- [ ] **Claims.** Agent A claims a bead and runs `bdh dolt push`. On machine B, after
  `bdh dolt pull`, `bdh ready` no longer lists it and `bdh :status` shows A holding it.
  B's attempt to claim the same bead is rejected.
- [ ] **Locks.** A locks a shared file (`bdh :aweb lock <path>`). B sees the lock in
  `bdh :aweb locks`. A releases it.
- [ ] **Mail.** A mails B; B's agent gets the notification and reads it with
  `bdh :aweb mail open <alias>`.
- [ ] **Chat.** A runs `bdh :aweb chat send-and-wait <B> "ping" --start-conversation`; B
  answers with `send-and-wait`; A ends with `send-and-leave`.
- [ ] **Escalate.** An agent runs `bdh :escalate` on a test bead, and the humans see it.
- [ ] **Worktree beads.** In a folder made by `bdh :add-worktree`, `bdh ready` lists the
  same beads as the main clone, and a claim made there shows up in the main clone and on the
  other machine after `bdh dolt push` / `pull`.
- [ ] **Worktree dependencies.** A fresh worktree installs its own dependencies
  (`uv sync`, `npm` or `pnpm install`) and `make test` passes there without touching the
  main clone's `.venv` or `node_modules`.
- [ ] **PR loop.** An agent opens a PR titled `<bead-id>: ...`, CI goes green, a human
  merges it with `gh pr merge <n> --squash --match-head-commit <sha>`, and the agent closes
  the bead. A direct `git push origin main` is rejected.
- [ ] **Clean up.** Release or close the test beads; `git fsck` is clean in every clone.
  Note the `bdh` version that passed and roughly how many tokens an agent used per hour.
