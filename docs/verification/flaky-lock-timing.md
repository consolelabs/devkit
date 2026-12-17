# Verification: flaky-lock-timing

Fixes the two open flaky suites from the 30-day `test.yml` failure audit. `lib/wrap/report-lint.sh` fed every quiet grep through `printf | grep -q` under pipefail; a captured failing run showed `printf=141 grep=0` on a 613 byte report, so a present `**Built:**` or `**Seam:**` line read as missing and `test-harvest-sweep` failed on macOS. The quiet greps now read here-strings. `test-goal-lock` case 10 raced a 0.6 s child sleep against a 350 ms floor (CI saw 322 ms); the child now holds fd 9 until a release file and a non-blocking flock probe reads the hold. The `test-harvest-sweep` AC30 overlay check globbed the shared temp dir; it now uses a private temp root.

## Green run

```text
Command: for w in 1 2 3; do ( for i in $(seq 1 10); do nice -n 10 bash tests/test-harvest-sweep.sh >/dev/null 2>&1 || echo FAIL; done ) & done; wait
Exit: 0
Output: 0 of 30 suite runs failed (3 parallel workers, host load average about 40 on 14 cores)

Command: for i in $(seq 1 20); do nice -n 10 bash tests/test-goal-lock.sh >/dev/null 2>&1 || echo FAIL; done
Exit: 0
Output: 20 of 20 passed; case 10 prints "short child inheriting fd 9 holds lock after parent KILL, next caller acquires on release"

Command: bash tests/run-all.sh --changed master --time
Exit: 0
Output: run-all: all 31 suites passed, 0 skipped for missing tooling (test-goal-lock, test-harvest-sweep, test-wrap-report-lint, test-pipefail-sigpipe-lint among them)

Command: bash tests/test-bash32-parse.sh
Exit: 0
Output: test-bash32-parse: PASS under /bin/bash (3.2) (281 shipped shell files parsed; wrap session and report-lint runtime verified)

Verdict: GREEN
```

## Negative control (RED -> GREEN)

```text
Command: the same 30-run harvest-sweep loop on master 3cd56527, before the fix
Exit: 1
Output: 10 of 30 suite runs failed: report-lint findings for a present Built/Seam line (rc 3 inside run_report on AC3, AC4, AC12, AC21, AC27; rc 1 on the fallback and AC10 lints) and 4 AC30 overlay leaks read from a parallel run's temp dir

Command: master 3cd56527 test-goal-lock.sh with `sleep 0.3` injected before the timer starts (a 300 ms scheduler stall), 10 runs
Exit: 1
Output: 10 of 10 failed: "inherited fd 9 test failed (rc=0 elapsed=158ms .. 273ms)"

Command: fixed test-goal-lock.sh with `sleep 1.0` injected after the parent KILL, 10 runs
Exit: 0
Output: 10 of 10 passed

Command: fixed test-goal-lock.sh with the child started under `9>&-` (the lock no longer inherited), 5 runs
Exit: 1
Output: 5 of 5 failed: "inherited fd 9 test failed (child=<pid> probe=0 rc=0)"

Verdict: RED, as expected
```
