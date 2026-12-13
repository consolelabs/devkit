# Spec: Primary devkit paths in consumer files

Status: VALIDATED (self-checked, independent review pending)
Lane: full
Depth: standard (existing root, hook and installer contracts)
Type: spec-feature

## Picture

    settings.json -> install and adopt -> identical hook commands
    DWARVES_KIT or primary root -> board shim and pane -> bin/board
    old or new project hooks -> adopt refresh -> one enabled set

## Design

Use the installed devkit root in new files. Keep the old symlink, operator file fallback, migration sources and ledger locations. Preserve local instructions and require an explicit swap for known pointers. A project may have unrelated devkit directories, so check the Claude root when stripping commands.

## Task Breakdown

- [x] TASK-001: Update the shared hook table and adoption templates. Acceptance: AC1 and AC3.
- [x] TASK-002: Reconcile both hook roots in adoption and wrap. Acceptance: AC2 and AC3.
- [x] TASK-003: Align board consumers, commands, skills and examples. Acceptance: AC1 and AC4.

## Acceptance criteria

- AC1: New project files and board shims use the primary root. Overrides still work.
- AC2: Refresh removes stale hooks under either root, preserves unrelated settings and reaches a byte-stable result.
- AC3: The plugin and shell hook tables match. Legacy reads and explicit pointer swaps still work.
- AC4: The board pane and Hermes examples use devkit. The board pane respects DWARVES_KIT.

## Test plan

| Row | AC | Case | Expected result |
|---|---|---|---|
| A | AC1 | Fresh install, board init and explicit override | New files use devkit and the override wins |
| B | AC2 | Refresh each root alongside a local hook twice | No stale command, byte-identical second result |
| C | AC3 | Compare tables, then drop a hook or argument | Equal tables, both mutations fail |
| D | AC3 | Old symlink, mixed operator files and edited pointer | Legacy data and local edits survive |
| E | AC4 | Resolve the pane with HOME, no HOME and an override | Home path, tilde path and custom path |
| F | AC4 | Check the shipped Hermes skills and example files | Commands use the primary root |

## Grounding

Read-only samples from the installed command templates and the pane source follow. The hook shape uses a literal home variable and both command paths share a root.

```text
$ jq -r '.hooks.PreToolUse[0].hooks[0].command' settings.json
bash $HOME/.claude/devkit/hooks/anchor-root.sh $HOME/.claude/devkit/hooks/safety-gate.sh
$ sed -n '55,58p' integrations/claude-code/board-pane/hooks/register.tsx
  const kit = await $.env.get('DWARVES_KIT')
  if (kit) return `${kit}/bin/board`
  const home = await $.env.get('HOME')
  return `${home ?? '~'}/.claude/devkit/bin/board`
$ grep -F 'board health run' integrations/hermes/skills/kit-board/SKILL.md
 how are the boards / over limit    ~/.claude/devkit/bin/board health run --dry-run --force
$ sed -n '28p' examples/hello-spec/.kit.toml
         # what resolved at adopt time (operator ~/.config/devkit/kit.toml, else the kit default
```

| Mutation | Fixture and code path | Failing check |
|---|---|---|
| Restore the parent writer and settings | The stale hook and the local command enter the project merge together | test-adopt.sh rejects the old pointer and stale wiring |
| Remove a stop hook or its argument | The normalized settings and plugin tables differ | test-settings-parity.sh reports the missing row |
| Restore the parent pane resolver | The plugin starts with no override and records the board process argument | band.test.tsx fails the HOME and tilde cases |
| Restore the old example or skill | The compatibility suite reads the shipped files directly | test-devkit-rename-compat.sh reports the stale consumer or config comment |

## Verification

```bash
bash tests/test-adopt.sh
bash tests/test-settings-parity.sh
bash tests/test-devkit-rename-compat.sh
bash tests/test-wrap-adopt.sh
claude plugin test integrations/claude-code/board-pane
bash tests/test-board-hermes.sh
bash tests/test-onboard-detect.sh
bash tests/run-all.sh --changed --time
```

## After state

Consumers use ~/.claude/devkit. Hosts with only the old install need to rerun the existing installer before using the new paths.
