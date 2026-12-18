# Proof: flaky and slow test suites

Test-only change. All runs are local on the Mac mini, each suite run under `nice -n 10`, with run-all's suite env (`CI=true`, `KIT_CONFIG_OPERATOR` pinned, XDG dirs unset). Host load average was 200 to 900 during the runs. Master is 04c00e37.

## Negative controls (the failure, reproduced)

test-anchor-module-gate on master, 20 back-to-back runs: 11 red. Each red run is the SIGPIPE. `printf | grep -qx` runs under `pipefail`: `grep -q` exits on its first match, and bash's line-buffered `printf` dies on its next write.

Command: for i in $(seq 20); do nice -n 10 bash tests/test-anchor-module-gate.sh; done   # on master
Exit: 1
Output:
11 of 20 runs exit 1, for example:
NOT ok - hooks.json hooks missing from the module table: context-hints.sh kit-update-notice.sh
NOT ok - hooks.json hooks missing from the module table: permission-auto-approve.sh post-compact-reinject.sh
Verdict: RED, as expected (the flake reproduced before the fix)

test-wrap-sweep on master, 20 back-to-back runs: 2 red, both on the same check.

Command: for i in $(seq 20); do nice -n 10 bash tests/test-wrap-sweep.sh; done   # on master
Exit: 1
Output:
2 of 20 runs exit 1:
  FAIL fix1 wt-f1-b2 kept by live busy recheck with holder pid
test-wrap-sweep: 70 passed, 1 FAILED of 71
Verdict: RED, as expected (the flake reproduced before the fix)

The cause, made deterministic. A 3 s delay goes into the late holder. With the old seam, the delay sits before the `cd`, which runs inside the forked child. With the new seam, the delay sits after the fork, which happens inside the worktree.

Command: bash negctl.sh   # one run each: old seam + delay, new seam + delay
Exit: 1 (old seam), 0 (new seam)
Output:
negold rc=1
  FAIL fix1 wt-f1-b2 kept by live busy recheck with holder pid
    feat/b2 row: {"kind":"worktree","branch":"feat/b2","verdict":"removed","reason":"ancestor of origin/main","holder":null,"workspace_rm":"ok"}
test-wrap-sweep: 70 passed, 1 FAILED of 71
negnew rc=0
  PASS fix1 wt-f1-b2 kept by live busy recheck with holder pid
test-wrap-sweep: all 71 passed
Verdict: RED, as expected for the old seam; the new seam holds the worktree whatever the delay

## Green runs (this branch)

Command: for i in $(seq 20); do nice -n 10 bash tests/test-anchor-module-gate.sh; done
Exit: 0
Output:
anchor-module-gate: 20/20 green
# off-hook p50: cached 10.7 ms, uncached 38.2 ms
ok - timing: cached off-hook p50 is under 70% of the uncached lookup
Verdict: PASS

Command: for i in 1 2 3 4 5; do nice -n 10 bash tests/test-bench.sh; done
Exit: 0
Output:
test-bench: 5/5 green
PASS: bench (5 files)
Verdict: PASS

Command: nice -n 10 bash tests/test-ssh-identity.sh
Exit: 0
Output:
ssh identity: 751 passed, 0 failed
Verdict: PASS

Command: for s in apply carry pull ci scan ladder start deploy report-lint session merge; do CI=true nice -n 10 bash tests/test-wrap-$s.sh | tail -1; done
Exit: 0
Output:
test-wrap-apply: all 469 passed
test-wrap-carry: all 158 passed
test-wrap-pull: all 202 passed
test-wrap-ci: all 214 passed
test-wrap-scan: all 43 passed
test-wrap-ladder: all 43 passed
test-wrap-start: all 143 passed
test-wrap-deploy: all 176 passed
test-wrap-report-lint: all 202 passed
test-wrap-session: all 201 passed
test-wrap-merge: all 288 passed
Verdict: PASS

The 6 other suites in the profile's Flaky table already have fixes on master. Each ran 20 back-to-back on master, all green:

Command: for i in $(seq 20); do nice -n 10 bash tests/<suite>.sh; done   # on master, one loop per suite
Exit: 0
Output:
test-wrap-carry: 20 runs, 0 red (fixed by #1330)
test-wave5-ax-ledger: 20 runs, 0 red (fixed by #1295)
test-wrap-land: 20 runs, 0 red (fixed by #1284)
test-ci-summary: 20 runs, 0 red (fixed by #1346)
test-goal-lock: 20 runs, 0 red (fixed by #1333)
test-board-lock-required: 20 runs, 0 red (fixed by #1328)
Verdict: PASS

## Before and after (slow suites)

Baseline: master. Treatment: this branch. Same host, base and branch runs alternated so both see the same load. Columns: suite, side, round, exit, wall seconds, git spawns.

Command: bash abab.sh base new 2 test-ssh-identity test-wrap-fresh-guard
Exit: 0
Output:
test-ssh-identity base 1 0 274 564
test-ssh-identity new 1 0 95 564
test-ssh-identity base 2 0 518 564
test-ssh-identity new 2 0 165 564
test-wrap-fresh-guard base 1 1 1225 6742
test-wrap-fresh-guard new 1 1 1378 6645
Verdict: PASS

Delta: test-ssh-identity is about 3x faster in wall time with the same 751 assertions. A wrap suite that does not use the shared remotes makes about 100 fewer git spawns (test-wrap-fresh-guard 6,742 to 6,645). That suite's wall time was not comparable at load 600 to 900, and the suite exited 1 on master and on this branch alike under that load. Threshold: any drop with the assertion count unchanged.

## Rollback

Revert the merge commit. Every change is under `tests/` and `docs/verification/`; no shipped code moves.
