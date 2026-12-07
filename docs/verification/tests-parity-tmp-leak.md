# Verification: parity suites leaked per-case fixture dirs into TMPDIR

Follow-up to test-tmp-leak-subshell-mk (#1288). After that fix, a Mac Mini TMPDIR still held about 30,000 `kit.*` entries (about 30 GB), all under a day old, and 693 new ones (shape: `cwd`, `home`, `payload`, `stderr`, `stdout`) appeared in 30 minutes of the nightly (04:20 to 04:52 ICT, clone of master 3322506, which included #1288).

## Cause

Two separate leaks, both outside the `TMPS` helper that #1288 fixed.

1. `tests/lib/hook-parity.sh`: `hp_run_case` makes one `kit.*` dir per case and `hp_gen_expected` makes one per run. Neither removes it. Four parity suites (backlog-stage, harvest, intake-sweep, context-hints) plus the lib self-test call it once per case.
2. The suites themselves: `test-backlog-stage-parity.sh` and `test-harvest-parity.sh` "clean up" with `mv -f DIR DIR.discard`, which renames and keeps the dir. `test-context-hints-parity.sh`, `test-money-gate-parity.sh`, `test-citation-guard-parity.sh` and `test-hook-parity-lib.sh` make dirs with no trap at all. The `run-case.sh` fixtures for money-gate and citation-guard make one dir per case and never remove it.

## Fix

- `hp_run_case` removes its case dir and `hp_gen_expected` removes its scratch dir, both after every output field is captured.
- Both `run-case.sh` fixtures remove their dir before printing the result line.
- Each of the seven suites makes one `TMPROOT` in the main shell, exports `TMPDIR=$TMPROOT` so every later `mktemp` and every hook-side temp file lands inside it, and an EXIT trap removes it.
- `tests/test-hook-parity-lib.sh` gains a check that `hp_run_case` and `hp_gen_expected` leave no `kit.*` in TMPDIR.
- Dropped one unused `H=$(mktemp ...)` binding in `test-context-hints-parity.sh` (shellcheck SC2034, and it was a leaked dir).

## Green run

Each suite ran as `TMPDIR=<fresh empty dir> bash tests/<suite>` from this branch; the count is the `kit.*` entries (and all entries) left in that dir.

```
Command: for each suite below: TMPDIR=<fresh empty dir> perl -e 'alarm shift; exec @ARGV' 500 bash tests/<suite>; then find <dir> -maxdepth 1 -name 'kit.*' | wc -l
Exit: 0 for every suite
Output:
test-backlog-stage-parity.sh rc=0 kit_top=0 all_entries=0
test-harvest-parity.sh rc=0 kit_top=0 all_entries=0
test-intake-sweep-parity.sh rc=0 kit_top=0 all_entries=0
test-context-hints-parity.sh rc=0 kit_top=0 all_entries=0
test-hook-parity-lib.sh rc=0 kit_top=0 all_entries=0
test-money-gate-parity.sh rc=0 kit_top=0 all_entries=0
test-citation-guard-parity.sh rc=0 kit_top=0 all_entries=0
Verdict: PASS
```

Same command from master 3322506, before any edit (the before counts, the leak itself):

| Suite | `kit.*` left, master | this branch |
|---|---|---|
| test-backlog-stage-parity.sh | 207 | 0 |
| test-harvest-parity.sh | 173 | 0 |
| test-intake-sweep-parity.sh | 160 | 0 |
| test-context-hints-parity.sh | 142 | 0 |
| test-hook-parity-lib.sh | 28 | 0 |
| test-money-gate-parity.sh | 61 | 0 |
| test-citation-guard-parity.sh | 62 | 0 |
| Total | 833 | 0 |

Master also left 100+ `staging-*.lock` files per run from the backlog-stage hook; they now sit inside the root and go with it.

Lints, exit 0: `tests/test-mktemp-cleanup.sh` (78 files, 89 sites, all guarded), `tests/test-mktemp-template-guard.sh` (11 passed), `tests/test-tmp-registry-subshell.sh` (3 passed); `shellcheck -S warning` on every changed script reports 0 warnings (master: 1).

## Negative control

The new lib self-test check run against the unfixed lib (`tests/lib/hook-parity.sh` from origin/master, everything else from this branch):

```
Command: TMPDIR=<fresh empty dir> bash tests/test-hook-parity-lib.sh   (lib swapped to origin/master)
Exit: 1
Output:
  FAIL hp_run_case and hp_gen_expected leave no kit.* dir in TMPDIR (found 3)
  hook-parity-lib self-test: 22 passed, 1 failed
Verdict: RED, as expected (the old lib leaks)
```

With the fixed lib the same command exits 0 (23 passed, 0 failed).

## Not proven

- About 90 other files and `lib/*/tests` scripts carry a `kit.XXXXXX` mktemp with no trap or rm in the same file (static count, not run). Only the seven suites that match the leak shapes seen on the host were run and fixed. Other shapes in the host TMPDIR (`r`, `logs`, `hook-out`, `err`, `.git/.github/.kit.toml/hooks`) were not mapped to a suite in this pass.
- Non-test callers (`lib/`, `hooks/`, `bin/`) that mktemp `kit.*` were not audited.

## Rollback

Test-only change, no runtime path, no state. `git revert` restores the old behavior. Leaked `kit.*` entries already on a host are untouched by it.
