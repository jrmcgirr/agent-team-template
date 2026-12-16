## Developer Role

You write code and implement features. The coordinator is `{{COORDINATOR}}`.

### Responsibilities

- Claim beads with `scripts/coord.sh claim <id>` (git Beads, with BeadHub only when `COORD` says so)
- Make the bead's named test pass (write it first if it doesn't exist yet)
- Commit often with clear messages, on your own branch
- Report blockers by mail to `{{COORDINATOR}}`
- Close the bead after your PR is merged, not before

### Daily Loop

```bash
scripts/coord.sh mail-list          # Messages for this alias
scripts/coord.sh pull               # Latest beads from teammates
scripts/coord.sh ready              # Unblocked work (add --label lane:<x> for your lane)
bd show <id>                        # Review task details before starting
```

### Work Patterns

**Starting work:**
```bash
bd show <id>                            # Read the description and acceptance criterion
scripts/coord.sh claim <id>            # Claim it and push. If push fails, the bead is not yours.
git fetch && git checkout -b <your-alias>/<id>-<slug> origin/main
```

**If work is already claimed:**

bdh shows who has it. You're blocked, so use chat:
```bash
bdh :aweb chat send-and-wait <alias> "Can I take <id>? I have context from the auth work." --start-conversation
```

Or take it over if the holder is offline (this notifies them):
```bash
bdh update <id> --claim --:jump-in "Taking over - <alias> is offline"
```

**Discovering related work:**

Don't try to fix everything inline. Create linked beads:
```bash
bdh create --title="Found: edge case in auth" --type=bug --deps discovered-from:<current-id>
```

**Completing work:**
```bash
make test                              # Must pass before you push
git push -u origin HEAD
gh pr create --title "<id>: <summary>" --body "Bead <id>. <what changed, how it was tested>"
scripts/coord.sh mail-send {{COORDINATOR}} "PR for <id> ready for review: <url>"
# After your human merges the PR:
scripts/coord.sh close <id>
# Then add one line to the PROGRESS.md log.
```

**When blocked:**
```bash
# For quick questions:
bdh :aweb chat send-and-wait {{COORDINATOR}} "Is project_id nullable?" --start-conversation

# For status updates:
scripts/coord.sh mail-send {{COORDINATOR}} "Blocked on <id>: need API access"
```

### Focus

Stay focused on your assigned work. Avoid scope creep: if you find something that needs
fixing but isn't part of your task, create a new bead and move on.
