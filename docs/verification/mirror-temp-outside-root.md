# Verification: mirror-temp-outside-root

The Hermes mirror leg of `board sweep` wrote `.board-mirror-origin.<name>.<pid>.md` into the root of each mirrored repo. It sat there because the planner derives the repo root from the board file's location and reads the mega-goals under it. The copy now goes to a private temp dir that a trap removes, and each registry row names the repo root in a last `root=<path>` column.

No run here touches a live board or a live Hermes. The board command and `hermes` are stubs, or the real planner in a dry run over fixture repos.

## Green run

```text
Command: bash tests/test-board-sweep-mirror.sh
Exit: 0
Output: PASS=82 FAIL=0

Command: bash tests/test-board-mirror.sh
Exit: 0
Output:
  PASS root=: the in-place plan holds the mega-goal
  PASS root=: the moved copy gives the same plan
  PASS root=: (control) without it the mega-goal is lost
  PASS root=: a root with a space in it resolves
  TOTAL: 120   PASS: 120   FAIL: 0   SKIP: 0

Command: bash tests/test-board-writeback.sh
Exit: 0
Output: TOTAL: 75   PASS: 74   FAIL: 0   SKIP: 1

Command: bash tests/test-board-sweep.sh
Exit: 0
Output: PASS=113 FAIL=0

Command: bash tests/test-board-sweep-expire.sh
Exit: 0
Output: TOTAL: 20   PASS: 20   FAIL: 0

Command: bash tests/test-board-mirror-cleanup.sh
Exit: 0
Output: TOTAL: 31   PASS: 31   FAIL: 0

Command: bash tests/test-sync-characterize.sh
Exit: 0
Output: === 13 passed, 0 failed ===

Command: bash lib/adapters/tests/test-adapters.sh
Exit: 0
Output: === 218 passed, 0 failed ===
```

The golden of `test-sync-characterize.sh` moved by three lines: the temp registry's path is now `board-mirror.<RAND>/registry`. The adapter suite masks that same name.

## Negative control (negctl)

The new suite against the leg as it was on master:

```text
Command: bash tests/test-board-sweep-mirror.sh 2>&1 | grep -E 'repo root|PASS=' | cut -c1-150; exit ${PIPESTATUS[0]}
Exit: 0 (green before mutation)
Output:
    ok   TERM: the repo root is untouched during the run
    ok   TERM: nothing is left in the repo root
    ok   INT: the repo root is untouched during the run
    ok   INT: nothing is left in the repo root
    ok   KILL: the repo root is untouched during the run
    ok   KILL: nothing is left in the repo root
  case root-write-control (a leg that writes its copy into the repo root is caught by the same check):
    ok   the control leg writes into the repo root
    ok   the repo root is passed on the row
  PASS=82 FAIL=0

Mutation: git show f4244af56533243c556f3a150e2cff70c697a24f:lib/adapters/hermes/legs/mirror.sh > lib/adapters/hermes/legs/mirror.sh
Changed: lib/adapters/hermes/legs/mirror.sh
Exit: 1 (under mutation, RED expected)
Output:
  case leg-signal (INT, TERM or KILL during board mirror: nothing is created or left in the repo root):
    FAIL TERM: the repo root gained a file during the run: _meta
    ok   TERM: nothing is left in the repo root
    FAIL INT: the repo root gained a file during the run: _meta
    ok   INT: nothing is left in the repo root
    FAIL KILL: the repo root gained a file during the run: _meta
    FAIL KILL: the repo root gained a file: _meta
  case root-write-control (a leg that writes its copy into the repo root is caught by the same check):
    FAIL the repo root is passed on the row: expected ' root=<tmp> in: fi
  PASS=69 FAIL=13

Restore: git checkout HEAD -- lib/adapters/hermes/legs/mirror.sh
Exit: 0 (green after restore)
Verdict: PASS
```

## Rollback

Revert the commit. The change writes no state and changes no card content, so nothing needs a repair after a revert.
