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

## Verification

```bash
bash tests/test-adopt.sh
bash tests/test-settings-parity.sh
bash tests/test-devkit-rename-compat.sh
bash tests/test-wrap-adopt.sh
bash tests/test-board-hermes.sh
bash tests/test-onboard-detect.sh
bash tests/run-all.sh --changed --time
```

## After state

Consumers use ~/.claude/devkit. Hosts with only the old install need to rerun the existing installer before using the new paths.
