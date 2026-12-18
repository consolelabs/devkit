# Verification: adopt-fork-budget

`lib/adopt.sh` forked `dirname` once per module in three loops (56 forks on a fresh repo, now 20). `tests/test-adopt.sh` makes 126 adopt runs, so those forks set its wall time. On the Mini nightly (niced, load 40+) the suite ran 118s against a 118s ceiling and was killed, which paged `kit-regression-failed`. The fix computes the kit root dir once. The ceiling is not changed here: the nightly launcher applies a floor (ops-toolkit, separate PR).

## Green run

```text
Command: bash tests/test-adopt.sh
Exit: 0
Output:
ok - a fresh adopt forks dirname at most 30 times (got 20)
---
PASS=101 FAIL=0
Verdict: PASS

Command: bash tests/run-all.sh
Exit: 0
Output: run-all: all 44 suites passed, 0 skipped for missing tooling
Verdict: PASS
```

## Negative control

The new case run against the previous `lib/adopt.sh` (HEAD before this branch) fails, so the budget pins the fix.

```text
Command: bash tests/test-adopt.sh   (with the old lib/adopt.sh)
Exit: 1
Output:
NOT ok - a fresh adopt forked dirname 56 times, want <= 30
PASS=100 FAIL=1
Result: RED as expected
```

## Final run

```text
Command: bash tests/test-adopt.sh
Exit: 0
Output: PASS=101 FAIL=0
Verdict: PASS
```

## Not proven here

The three consecutive green nightly runs with no host-state write were not completed: the Mini load average was 40 to 850 during the window and the full run (429 suites) hit its bound. See the ops-toolkit PR for the launcher change and its test.

## Rollback

Revert the commit. `kit_root_dir` is local to `lib/adopt.sh`; nothing else reads it.

Verdict: PASS
