# Proof of done: wrap-carry autoland park flake

Headless test fix, no visible surface. Scheduled run 49572837562 (head 08fe006d, job `test (macos-latest, shard 1/5)`) failed one check in `tests/test-wrap-carry.sh`:

```
!   FAIL autoland park: the pending-checks wait drops the lock while apply still runs
test-wrap-carry: 157 passed, 1 FAILED of 158
```

## Root cause

A test race. Production lock logic is correct.

- `lib/wrap/wrap-carry.sh` prints `opened PR #42` (line 122), then calls `_wrap_lock_pause` (line 154).
- `_wrap_lock_pause` calls `_wrap_repo_lock_release` (`lib/wrap/wrap-common.sh:1182`), which enters the lock gate first (`:1101`, `_sweep_lock_gate_enter`).
- Without `flock` (macOS has none), the gate enter spawns `perl` (`lib/wrap/wrap-sweep.sh:178-189`). Under CI load that spawn takes long enough that the lock dir still exists when the test looks.
- `tests/test-wrap-carry.sh` polled for the `opened PR #42` line, then checked `[ ! -d "$PK_LOCK" ]` once. The line prints before the drop, so the check can run first.
- The lock does drop: the pending-checks wait runs up to 300s with the lock released. Only the test's sync point was early.

## Fix

Test only. After the existing `apply reaches the pending-checks wait` check, wait (bounded, 20s) for the first pending-checks `gh pr view 42 ... statusCheckRollup,mergeStateStatus` call in the gh stub log. `_autoland_carry` makes that call only after `_wrap_lock_pause` returned, so the lock is already dropped. The `drops the lock while apply still runs` assertion is unchanged (dir absent AND apply alive). A timeout falls through to the same assertion, which then fails honestly.

## Reproduction (deterministic, no CPU burn)

A PATH shim `perl` sleeps 2s once, on the first gate-enter after `alpark.out` holds `opened PR #42`. It forces the exact failing order without load. The shim is scratch only and is not committed.

### RED on 08fe006d (pre-fix test, shim on, Homebrew bash 5.3.20)

Command: `SHIM_ROOT=<dir> TMPDIR=<dir> PATH=<shimdir>:$PATH /opt/homebrew/bin/bash tests/test-wrap-carry.sh`
Exit: 1
Output:
```
  PASS autoland park: apply reaches the pending-checks wait
  FAIL autoland park: the pending-checks wait drops the lock while apply still runs
test-wrap-carry: 157 passed, 1 FAILED of 158
```

Verdict: RED

### Negative control: the same shim against the fixed test is GREEN

Command: same as above, on `/opt/homebrew/bin/bash` and on `/bin/bash`
Exit: 0, 0
Output:
```
/opt/homebrew/bin/bash (5.3.20)  delayed=yes  autoland park: the pending-checks wait drops the lock while apply still runs  PASS  test-wrap-carry: all 158 passed
/bin/bash (3.2.57)               delayed=yes  autoland park: the pending-checks wait drops the lock while apply still runs  PASS  test-wrap-carry: all 158 passed
```

## Green run (no shim), 5 consecutive runs per bash

Command: `$bash tests/test-wrap-carry.sh` x5 for each of `/opt/homebrew/bin/bash` and `/bin/bash`
Exit: 0 for all 10
Output:
```
/opt/homebrew/bin/bash run1 rc=0 test-wrap-carry: all 158 passed
/opt/homebrew/bin/bash run2 rc=0 test-wrap-carry: all 158 passed
/opt/homebrew/bin/bash run3 rc=0 test-wrap-carry: all 158 passed
/opt/homebrew/bin/bash run4 rc=0 test-wrap-carry: all 158 passed
/opt/homebrew/bin/bash run5 rc=0 test-wrap-carry: all 158 passed
/bin/bash run1 rc=0 test-wrap-carry: all 158 passed
/bin/bash run2 rc=0 test-wrap-carry: all 158 passed
/bin/bash run3 rc=0 test-wrap-carry: all 158 passed
/bin/bash run4 rc=0 test-wrap-carry: all 158 passed
/bin/bash run5 rc=0 test-wrap-carry: all 158 passed
```

## Guards and lints

Command: `bash tests/test-mktemp-template-guard.sh; bash tests/test-pipefail-sigpipe-lint.sh; bash tests/test-locale-temp-env-lint.sh; bash scripts/check-features-sync.sh; shellcheck -S warning tests/test-wrap-carry.sh; bin/test-affected --base origin/master`
Exit: 0
Output:
```
=== 11 passed, 0 failed ===
test-pipefail-sigpipe-lint.sh: 6 passed, 0 failed
test-locale-temp-env-lint.sh: 5 passed, 0 failed
feature-registry: docs/reference/FEATURES.md is fresh
shellcheck: no findings
test-affected: 1 selected, 1 pass, 0 cached, 0 fail, 0 timeout, 0 uncovered
```

`scripts/test-affected.sh` does not exist; the tool is `bin/test-affected`.
