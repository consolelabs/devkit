# Proof: the check-cache lock is never written onto a folder

An old-style cache lock is a folder. Bash opens a non-regular path under `set -C` without `O_EXCL`, so a folder moved away between its stat and its open left an empty lock file with no owner. Writers then gave up after 4 s, lost their entries and left the lock. `_check_cache_put` now skips the write while the lock is a folder and takes the stale-lock path.

The window is narrowed to one case: an old-version writer would have to create and remove its folder between the `-d` test and the open.

## Run

```
Command: bash tests/test-wave5-ax-ledger.sh
Exit: 0
Output:
  PASS a folder lock is never opened for writing (on a folder: 0, free: 1)
  wave5-ax-ledger: 139 passed, 0 failed
Verdict: PASS
```

The same suite also passed 139 of 139 under `/bin/bash` 3.2, run before the check gained its own lock cleanup.

## Negative control

The new test file, run in a throwaway copy of `origin/master` (old `lib/gate/gate-ledger.sh`):

```
Command: bash tests/test-wave5-ax-ledger.sh
Exit: 1
Output:
  FAIL a folder lock is never opened for writing (on a folder: 1, free: 1)
  wave5-ax-ledger: 138 passed, 1 failed
Verdict: RED
```

## The existing concurrent reclaim block, 30 rounds each

The suite's "6 concurrent writers reclaiming a dead lock" block, run alone, old and new code alternating in one script so both saw the same load (load average 29 at the start, 23 at the end). A round fails when fewer than 6 entries land or a lock or temp file is left.

```
Command: a scratch script around that block, 30 rounds per tree, alternating
Exit: 0
Output:
  old: 9/30 rounds failed (8 left an empty lock)
  new: 0/30 rounds failed (0 left an empty lock)
Verdict: PASS
```

The ninth old-code failure kept 2 of 6 entries and left no lock; its cause is unknown, and it did not show in 30 new-code rounds.

## Affected suites

```
Command: RUN_ALL_JOBS=3 bash tests/run-all.sh --changed --time
Exit: 1
Output:
  91 suites (86 run, 5 cached), every one ok
  HOST STATE MUTATED: 1 entry, a live hook log on the shared host
Verdict: INCONCLUSIVE
```

The exit came from the host-state guard only. A rerun with that log ignored and 2 jobs hit the runner's 300 s ceiling on three suites under load, and the guard saw a real host job's run log. Those three, run directly:

```
Command: bash tests/test-registry-freshness-guard.sh; bash tests/test-ship-gate-impl-notes.sh; bash tests/test-wave-rid-check.sh
Exit: 0
Output:
  PASS=29 FAIL=0
  PASS=19 FAIL=0
  ALL PASS
Verdict: PASS
```

## Other `set -C` locks

- `$reclaim` in `_check_cache_put`: it has only ever been a file, so it cannot meet a folder.
- No other `set -C` lock in `lib/`.
- `tests/lib/host-slots.sh`: `<slot>.lock` was a folder in older trees, so two tree versions on one host could meet. It is outside `lib/` and left unchanged.
