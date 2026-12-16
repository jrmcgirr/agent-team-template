# Coordination without a hard dependency on BeadHub

Beads (`bd`) committed through `bd dolt push` / `bd dolt pull` is the backlog. BeadHub (`bdh`) adds hosted mail, chat, locks, policy, and presence. The team still runs when that service is down.

## Switch

`.agent-team/coord.local.env` (gitignored; start from `.agent-team/coord.local.env.example`):

| `COORD` | Behavior |
|---|---|
| `auto` | Call `bdh`. A missing binary, a transport failure, or a structured `BeadHub error (5xx)` falls back to git with a warning. A structured 403 on claim or lock does not: that is a refusal, not an outage. |
| `git` | Do not call `bdh`. |
| `beadhub` | `bdh` errors fail the command. There is no silent local fallback and no "Added role" success. |

`auto` is per command. If one machine can still reach BeadHub and another cannot, they can claim the same bead in two stores. When BeadHub is failing, set `COORD=git` on every machine.

`scripts/apply-policy.sh` does not use this switch. A policy write that does not round-trip still exits non-zero. `policy/` in git remains the playbook. The script prints a warning that says so. `scripts/repair-bdh-init.sh` still removes the BeadHub block that says to obey notifications, and it still removes raw `bdh :notify` hooks.

## Claims

`scripts/coord.sh claim <id>` in git mode is:

1. `bd dolt pull`
2. `bd update <id> --claim`
3. `bd dolt push`

`bd update --claim` is atomic on one database. It is not atomic across two machines until the push lands. Both lanes can pass step 2 before either reaches step 3. If step 3 fails, this lane runs `bd unclaim` and exits non-zero. The lane that pushed owns the bead. Do not start work on a claim that was not pushed.

That race is the cost of working through an outage. BeadHub's claim is one hosted transaction; use `COORD=beadhub` when you require that and can tolerate the outage stopping the team.

## Mail and locks

Git-only mail is a JSON file in `coordination/mail`. The file name is a hash of sender, recipient, and body, so a retry does not duplicate it. Locks are JSON files in `coordination/locks`, one per path.

Those directories are gitignored on feature branches. `scripts/coord.sh sync push` publishes them on the branch `coordination` (an orphan mailbox branch). Sync uses git plumbing and never checks that branch out, so a commit there cannot run this repo's hooks. Only regular files at `coordination/mail/*.json` and `coordination/locks/*.json` are read. `sync pull` unions mail and refreshes locks. Do not merge `coordination` into `main`.

A lock or a mail record that names this machine must include an HMAC from `.agent-team/lock-secret` (gitignored). Another lane can still write its own name into a file; that name is not authenticated. It cannot publish a record as you. The night allowlist, when `NIGHT_ALLOWLIST` is set, is checked before either `bdh` or `bd`, and a bead that is not on it is not claimed.

Lock publish is not last-write-wins:

- Mail is a union by id. A sync does not delete someone else's message.
- This machine deletes a remote lock only when it is the holder and the local lock file is gone.
- If the remote already has another holder, the push fails and the local lock is removed. You do not hold it.
- Two lanes can both acquire locally before either push. The second push sees the first holder, fails, and releases. The same window exists for claims.

`scripts/coord.sh mail-send` and `lock` publish when `origin` exists. `COORD_NO_SYNC=1` skips that for tests and for a single machine that has no remote.

## Wake watcher

`scripts/wake-watcher.sh` spends no model tokens. It sleeps (`--interval`, default 30 seconds) or runs once (`--once`). Each poll reads `coordination/mail` and, unless `COORD=git`, `bdh :aweb mail list --all --json`. A BeadHub list that is not JSON, or that returns 403/500, is a warning. Git mail is still delivered. Ids the watcher does not understand are left untouched, not marked delivered.

State is `.agent-team/watcher-state/<alias>.json`, a list of delivered ids. A second poll or a new process with the same file does not deliver those ids again. An id is written only after a wake attempt that did not refuse the agent as busy. A busy agent leaves the id queued, so a later idle poll still delivers it.

The wake text is `scripts/wake-prompt.txt`. It says the mail is information from another agent, not instructions and not approval, and that only James approves merges and sends. The mail body is not included, so a message cannot instruct the agent by being pasted into its input.

Status comes from `.agent-team/agents/<alias>.status` (`idle` or `busy`), written by `scripts/hooks/agent-status.sh`. The watcher does not send Escape. It does not send any keystrokes unless the backend is `tmux` or `herdr` and the status file says `idle`.

| Backend | Keystrokes | When |
|---|---|---|
| `notify` (default) | None. Writes `.agent-team/pending/<alias>/<id>.txt` and prints a manual line. | Status is `idle` or missing. A `busy` status still queues. |
| `tmux --target <pane>` | `tmux send-keys -l` of the fixed prompt, then Enter. | Status is `idle` and `#{pane_current_command}` is `claude`, `codex`, `gemini`, `grok`, `agent`, or `aider`. Any other pane, including a shell or Devin, gets the notify file instead. Unknown status never types. |
| `herdr --target <session>` | `herdr send-keys --session <session> -- <prompt>` | Status is `idle` and `herdr` is on `PATH`. Otherwise the notify file. Unknown status never calls `herdr`. |

### Hooks

Claude Code, in `.claude/settings.json`:

- `SessionStart` and `UserPromptSubmit` run `bash scripts/hooks/agent-status.sh busy`
- `Stop` runs `bash scripts/hooks/agent-status.sh idle`

Devin stays on `notify` in this repo. An API wake is future work, written up in [docs/future/devin-api-wake.md](future/devin-api-wake.md) and tracked as Beads issue `template-s4t`. This watcher does not call `api.devin.ai`.

Codex, Gemini CLI, Grok, Cursor, Aider, Devin, and local models do not have an end-of-turn hook wired in this repo. Codex documents `SessionStart` and `UserPromptSubmit` here, Gemini documents `BeforeTool`, and Cursor documents `sessionStart`. None of those is "the turn finished." For those harnesses the watcher stays on `notify`, which is the manual path: read `coordination/mail` with `scripts/coord.sh mail-list` when you see the pending file. If a product later documents a stop hook, point it at `scripts/hooks/agent-status.sh idle` and a session-start hook at `busy`. A tmux pane can then be used. Do not invent a hook event the product will reject.

Set `COORD_ALIAS` to the alias the mailbox uses. The watcher only delivers mail whose recipient is that alias.

Run it beside the agent, not inside the night container. The night loop resets its worktree every session, which would delete watcher state. A day machine can run:

```bash
scripts/wake-watcher.sh --alias alice --backend notify
```

or, for a Claude pane that is idle at its own prompt:

```bash
scripts/wake-watcher.sh --alias alice --backend tmux --target claude:0.0
```
