# Spec: Primary devkit paths in consumer files

Status: VALIDATED (self-checked, independent review pending)
Lane: full
Depth: standard (existing root, hook and installer contracts)
Type: spec-feature

## Design

    settings.json -> install and adopt -> identical hook commands
    old or new project hooks -> adopt refresh -> one enabled set

Use the installed devkit root in new files. Keep the old symlink, operator file fallback, migration sources and ledger locations. Preserve local instructions and require an explicit swap for known pointers. A project may have unrelated devkit directories, so check the Claude root when stripping commands.

## Task Breakdown

- [x] Update portable references, the shared hook table and wrap's adoption checks.
- [x] Exercise both roots, repeat refresh and verify parity.

## Acceptance criteria

- New project files and board shims use the primary root. Overrides still work.
- Refresh removes stale hooks under either root, preserves unrelated settings and reaches a byte-stable result.
- The plugin and shell hook tables match. Legacy reads and explicit pointer swaps still work.

## Test plan

Run the refreshed adoption checks against master first. Expect a legacy pointer and stale hooks. Then exercise the real writer in isolated repositories and compare settings after two refreshes.

## Verification

```bash
bash tests/test-adopt.sh
bash tests/test-settings-parity.sh
bash tests/test-devkit-rename-compat.sh
bash tests/test-wrap-adopt.sh
bash tests/run-all.sh --changed --time
```

## After state

Consumers use ~/.claude/devkit. Hosts with only the old install need to rerun the existing installer before using the new paths.
