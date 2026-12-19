# Verification: mirror-plan-clock-race

`tests/test-board-mirror.sh` failed on master in one Linux shard: "root=: the moved copy gives the same plan". The failure is a flake, and it is not tied to Linux.

Each planned card body ends in a `synced: <now>` line. The test makes two plans and compares them. Its filter removed a `seen_at` key that a plan never holds, so the stamp stayed in. When a clock second passed between the two plans, they differed.

The planner is right. Its decisions do not depend on the clock: the stamp is not part of the row hash, and only a new card carries it. The fix runs the compared plans on one pinned clock and compares them byte for byte, with no filter.

The repeated runs found a second, rarer flake in the same suite, and this one is a product bug. `adapters_verb` piped `printf` into an `awk` that exits at the match. Under `pipefail`, a `printf` still writing at that moment dies of SIGPIPE, and a found verb reads as not found. `board mirror` then exits 64 with "--backlog-file is required". It stops before the planner runs, so no card changes.

No run here touches a live board or a live Hermes.

## Linux: before and after

Ubuntu 26.04 container (arm64), gawk, uutils `date`, `CI=true`, 4 runs at once.

```text
Command: bash tests/test-board-mirror.sh   (48 runs, before: d5a8973d)
Exit: 1 in 8 of 48 runs
Output:
  40  TOTAL: 120   PASS: 120   FAIL: 0
   7  TOTAL: 120   PASS: 119   FAIL: 1   root=: the moved copy gives the same plan
   1  TOTAL: 120   PASS: 117   FAIL: 3   the same case, plus the two NC1 cases the lost verb breaks

Command: bash tests/test-board-mirror.sh   (100 runs, after)
Exit: 0 in 100 of 100 runs
Output:
 100  TOTAL: 121   PASS: 121   FAIL: 0   SKIP: 0
```

A `date` stub that moves one second on every call makes the race certain:

```text
Command: PATH=<ticking date>:$PATH bash tests/test-board-mirror.sh   (3 runs each)
Output:
  before: FAIL root=: the moved copy gives the same plan   (3 of 3)
  after:  TOTAL: 121   PASS: 121   FAIL: 0                 (3 of 3)
```

Two plans of one board made 1.1 seconds apart differ as raw text and match once the `synced:` stamp is removed.

The lost verb, 4000 calls of `board mirror` each:

```text
  before: 3999 rc=0, 1 rc=64
  after:  4000 rc=0
```

One lost call in 4000 is too rare for the count alone to prove the fix. The large registry case below makes it certain.

## Linux: covering suites after the fix

```text
tests/test-board-sweep-mirror.sh     PASS=82 FAIL=0
tests/test-board-sweep.sh            PASS=113 FAIL=0
tests/test-board-sweep-expire.sh     PASS: 20   FAIL: 0
tests/test-board-writeback.sh        PASS: 74   FAIL: 0   SKIP: 1
tests/test-board-mirror-cleanup.sh   PASS: 31   FAIL: 0
lib/adapters/tests/test-adapters.sh  219 passed, 1 failed (the container has no uv, so its pytest case cannot run)
```

## macOS: covering suites after the fix

```text
tests/test-board-mirror.sh           PASS: 121   FAIL: 0
tests/test-board-sweep-mirror.sh     PASS=82 FAIL=0
tests/test-board-sweep.sh            PASS=113 FAIL=0
tests/test-board-sweep-expire.sh     PASS: 20   FAIL: 0
tests/test-board-writeback.sh        PASS: 74   FAIL: 0   SKIP: 1
tests/test-board-mirror-cleanup.sh   PASS: 31   FAIL: 0
tests/test-sync-characterize.sh      13 passed, 0 failed
tests/test-sync-dispatch.sh          20/20 passed
tests/test-sync.sh                   418 passed
lib/adapters/tests/test-adapters.sh  220 passed, 0 failed
```

## Negative control: the planner stops reading `root=`

The pinned compare still catches a wrong plan. The test is green before the break and green after the restore.

```text
Command: bash tests/test-board-mirror.sh 2>&1 | grep -E 'root=:|TOTAL'; exit ${PIPESTATUS[0]}
Exit: 1
Output:
=== root=: a board copy outside the repo plans exactly like the board in the repo ===
  PASS root=: the plans carry the pinned clock
  PASS root=: the in-place plan holds the mega-goal
  FAIL root=: the moved copy gives the same plan
  PASS root=: (control) without it the mega-goal is lost
  FAIL root=: a root with a space in it resolves
  TOTAL: 121   PASS: 119   FAIL: 2   SKIP: 0
Verdict: RED, as expected

Broke: sed -i.bak 's/\*" root="\*)/*" noroot="*)/' lib/adapters/hermes/board-mirror.sh (changed: lib/adapters/hermes/board-mirror.sh). Restored with git checkout; the tree is clean and the test is green again (exit 0).
```

## Negative control: the old verb lookup

```text
Command: bash lib/adapters/tests/test-adapters.sh 2>&1 | grep -E 'large registry|passed'; exit ${PIPESTATUS[0]}
Exit: 1
Output:
  FAIL a verb ahead of a large registry still resolves (bash) (want '0:<tmp>/bulk/aa/run.sh', got '141:<tmp>/bulk/aa/run.sh')
  FAIL a verb ahead of a large registry still resolves (/bin/bash) (want '0:<tmp>/bulk/aa/run.sh', got '141:<tmp>/bulk/aa/run.sh')
=== 218 passed, 2 failed ===
Verdict: RED, as expected

Broke: git show d5a8973dd837edc63cfd6ec5d0a5703cb2b4572a:lib/sync/adapters.sh > lib/sync/adapters.sh (changed: lib/sync/adapters.sh). Restored with git checkout; the tree is clean and the test is green again (exit 0).
```

The same two cases fail on Linux with the old `lib/sync/adapters.sh`, also with exit 141.

## Rollback

Revert the commits. Nothing writes state or changes card content.
