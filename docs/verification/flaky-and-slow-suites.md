# Proof: flaky and slow test suites

Test-only change. Every run below is local on the Mac mini, each suite run wrapped in `nice -n 10`, with run-all's suite env (`CI=true`, `KIT_CONFIG_OPERATOR` pinned, XDG dirs unset). Host load average was 200 to 650 during the runs.

## Negative controls (the failure, reproduced before the fix)

test-anchor-module-gate on master, 20 back-to-back runs: 11 failed. Each failure is the SIGPIPE: `printf | grep -qx` under `pipefail`, where `grep -q` exits on the first match and bash's line-buffered `printf` dies on its next write.

Command: for i in $(seq 20); do nice -n 10 bash tests/test-anchor-module-gate.sh; done (master 04c00e37)
Exit: 1 in 11 of 20 runs
Output:
NOT ok - hooks.json hooks missing from the module table: context-hints.sh kit-update-notice.sh
NOT ok - hooks.json hooks missing from the module table: permission-auto-approve.sh post-compact-reinject.sh

test-wrap-sweep on master, 20 back-to-back runs: 2 failed, both the same check. The test's seam forks the late holder with `( cd wt-f1-b2 && nohup sleep ... & )`, so the `cd` runs in the forked child; a starved child is still outside the worktree when the sweep's live busy recheck reads `lsof`.

Command: for i in $(seq 20); do nice -n 10 bash tests/test-wrap-sweep.sh; done (master 04c00e37)
Exit: 1 in 2 of 20 runs
Output:
  FAIL fix1 wt-f1-b2 kept by live busy recheck with holder pid
test-wrap-sweep: 70 passed, 1 FAILED of 71

## Green runs

Command: nice -n 10 bash tests/test-anchor-module-gate.sh
Exit: 0
Output:
# off-hook p50: cached 21.2 ms, uncached 62.9 ms
ok - timing: cached off-hook p50 is under 70% of the uncached lookup
Results: 61 passed, 0 failed

Command: nice -n 10 bash tests/test-ssh-identity.sh
Exit: 0
Output:
ssh identity: 751 passed, 0 failed

Command: CI=true nice -n 10 bash tests/test-wrap-apply.sh
Exit: 0
Output:
test-wrap-apply: all 469 passed

Command: CI=true nice -n 10 bash tests/test-wrap-carry.sh; CI=true nice -n 10 bash tests/test-wrap-pull.sh; CI=true nice -n 10 bash tests/test-wrap-ci.sh
Exit: 0
Output:
test-wrap-carry: all 158 passed
test-wrap-pull: all 202 passed
test-wrap-ci: all 214 passed

Command: for s in start deploy scan report-lint session ladder merge; do nice -n 10 bash tests/test-wrap-$s.sh | tail -1; done
Exit: 0
Output:
test-wrap-start: all 143 passed
test-wrap-deploy: all 176 passed
test-wrap-scan: all 43 passed
test-wrap-report-lint: all 202 passed
test-wrap-session: all 201 passed
test-wrap-ladder: all 43 passed
test-wrap-merge: all 288 passed

## Before and after (slow suites)

Baseline: master 04c00e37. Treatment: this branch. Same host, base and branch runs alternated so both see the same load.

Command: bash abab.sh base new 2 test-ssh-identity (wall seconds, git spawns)
Exit: 0
Output:
test-ssh-identity base 1 0 274 564
test-ssh-identity new 1 0 95 564
test-ssh-identity base 2 0 518 564
test-ssh-identity new 2 0 165 564

Delta: test-ssh-identity about 3x faster wall time, same 751 assertions. Threshold: any drop with the assertion count unchanged.

## Rollback

Revert the merge commit. Every change is under `tests/` and `docs/verification/`; no shipped code moves.
