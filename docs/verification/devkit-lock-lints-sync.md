# Proof: devkit-lock-lints-sync

Verifies three changes to the local devkit push/check loop:
1. `tests/test-meta.sh` no longer acquires the global host `run-lock.sh`.
2. `tests/test-mktemp-template-guard.sh` (rewritten to a single awk pass, <1s), `tests/test-registry-freshness-guard.sh`, and `tests/test-reserved-config-guard.sh` are promoted to `# always:`, and the first two are wired into `scripts/check.sh`.
3. `scripts/sync-generated.sh` (`--check` and `--fix`) checks and idempotently regenerates `docs/reference/FEATURES.md`, `hooks/codex-hooks.json`, `integrations/agent-skills/`, and `.cursor/rules/repokit.mdc`.

## Recorded run: focused suite with negative controls

Command: `bash tests/test-sync-generated.sh`
Exit: 0
Output:
```text
=== 1. test-meta.sh is decoupled from global run-lock ===
  PASS negative control: run_lock_exec waits on held lock
  PASS test-meta.sh exits 0 while run-lock is held
  PASS test-meta.sh never waited on the global run-lock
  PASS held run-lock left untouched by test-meta.sh
=== 2. scripts/sync-generated.sh --check and --fix (with negative controls) ===
  PASS --check passes on clean fixture
  PASS --fix is idempotent on clean fixture
  PASS negative control: --check fails on drifted fixture (rc=1)
  PASS negative control: --check names docs/reference/FEATURES.md
  PASS negative control: --check names hooks/codex-hooks.json
  PASS negative control: --check names integrations/agent-skills
  PASS negative control: --check names .cursor/rules/repokit.mdc
  PASS --fix repairs drifted fixture (rc=0)
  PASS --fix reports updated docs/reference/FEATURES.md
  PASS --fix reports updated hooks/codex-hooks.json
  PASS --fix reports updated integrations/agent-skills
  PASS --fix reports updated .cursor/rules/repokit.mdc
  PASS --check passes after --fix
  PASS --check passes on live repo
=== 3. run-all.sh --changed HEAD --list includes promoted always-on guards ===
  PASS run-all --changed HEAD --list includes test-mktemp-template-guard
  PASS run-all --changed HEAD --list includes test-registry-freshness-guard
  PASS run-all --changed HEAD --list includes test-reserved-config-guard

=== 21 passed, 0 failed ===
```

## Negative control

In `tests/test-sync-generated.sh`, two negative controls prove the checks fail when broken:
1. A live PID holds `KIT_TEST_LOCK_DIR`. `run_lock_exec` blocks and prints `waiting for test lock held by pid <pid>`, while `tests/test-meta.sh` finishes with exit 0 without waiting.
2. All four generated targets are deliberately drifted in a fixture copy (`docs/reference/FEATURES.md`, `hooks/codex-hooks.json`, `integrations/agent-skills/kit-demo/SKILL.md`, `AGENTS.md` without updating `.cursor/rules/repokit.mdc`). Running `bash scripts/sync-generated.sh --check "$FX"` returns exit 1 and names all four targets.

Verdict: RED (on drifted fixture, exit 1 naming all 4 stale targets; GREEN after `--fix`, exit 0)

## Static lints and owners

Command: `shellcheck -S warning scripts/sync-generated.sh scripts/check.sh tests/test-sync-generated.sh tests/test-meta.sh tests/test-mktemp-template-guard.sh tests/test-registry-freshness-guard.sh tests/test-reserved-config-guard.sh && bash scripts/check-owners.sh`
Exit: 0
Output:
```text
shellcheck clean
owners: 17 paths, all have a row
```
