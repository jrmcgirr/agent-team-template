# Agents

Any mix of coding agents can work in this repo. They share one rules file, one bead loop, and guards that do not live inside a single product.

| Agent | How it finds the rules | Night adapter |
|---|---|---|
| Claude Code | `CLAUDE.md` imports `@AGENTS.md` | `night/agents/claude.sh` (default) |
| OpenAI Codex | reads `AGENTS.md` | `night/agents/codex.sh` |
| Gemini CLI | `GEMINI.md` imports `@AGENTS.md` | `night/agents/gemini.sh` |
| Grok | `GROK.md` | `night/agents/grok.sh` |
| Cursor | `.cursor/rules/team.mdc` and `AGENTS.md` | `night/agents/cursor.sh` |
| Aider | `CONVENTIONS.md` and `.aider.conf.yml` | `night/agents/aider.sh` |
| Devin | `devin.md` | `night/agents/devin.sh` is a TODO: no local headless CLI |

Role playbooks are markdown in `policy/roles/`. `scripts/apply-policy.sh` pushes them to BeadHub. There is no per-agent copy of a playbook.

## Identity and lanes

Each agent gets its own worktree and BeadHub alias (`bdh :add-worktree`), and claims beads with `bdh update <id> --claim`. The night container registers `night-<n>-<run>` and can claim only ids baked into `night/approved-beads.txt`. Day agents do not add that file's entries; a human merges them.

## Adding an agent

1. Add a shim that tells it to follow `AGENTS.md`, in whatever place that product reads.
2. Point a hook at `scripts/hooks/pretool.sh` or `scripts/command_guard.py` if the product has a shell hook. The git hook in `hooks/` still runs either way.
3. For the night swarm, add `night/agents/<name>.sh` using only flags you have verified, and `night/allowlists/<name>.txt` with the API hosts. If the headless command is not documented, leave a TODO in the script and do not invent flags.
4. Set `AGENT=<name>` in `night/night.env`.

`night/launch.sh` builds one image. Claude Code is installed in that image. Other CLIs are expected on `PATH` inside the image when you select them; the adapter exits with an error if the binary is missing rather than downloading it during the run.
