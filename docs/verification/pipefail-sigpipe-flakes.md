# Proof: pipefail SIGPIPE flakes in test-modules-table and test-mktemp-template-guard

Test-only change. The same flake as test-anchor-module-gate (fixed in #1351): a producer piped into `grep -q` under `set -o pipefail`. `grep -q` exits on its first match, the producer's next write dies of SIGPIPE, and the pipeline reads as a failed match (exit 141). Sites fixed: tests/test-modules-table.sh lines 43, 44, 55 and tests/test-mktemp-template-guard.sh line 103 (case G2). Every assertion is kept. Host: Mac mini, `nice -n 10`, load average about 10. Master is d236d11c.

## Negative controls (the failure, reproduced)

NEGATIVE CONTROL 1: the match is on line 1 of a 4 MB producer, so `grep -q` exits long before the producer finishes. Old line forms exit 141, new forms exit 0. Sites 43, 55 and G2 are each shown.

Command: bash negctl.sh
Exit: 0
Output:
old43 rc=141
new43 rc=0
old55 rc=141
new55 rc=0
oldG2 rc=141
newG2 rc=0
Verdict: RED for the old forms, GREEN for the new forms

NEGATIVE CONTROL 2: the repo's own ratchet lint, with the baseline rows for these two suites removed. The old suites trip it on exactly the four fixed sites.

Command: bash tests/test-pipefail-sigpipe-lint.sh   # old suites + lowered baselines
Exit: 1
Output:
tests/test-mktemp-template-guard.sh:103: pipefail SIGPIPE risk (printf/echo | grep -q ...)
tests/test-modules-table.sh:43: pipefail SIGPIPE risk (| grep -q ...)
tests/test-modules-table.sh:44: pipefail SIGPIPE risk (| grep -q ...)
tests/test-modules-table.sh:55: pipefail SIGPIPE risk (printf/echo | grep -q ...)
pipefail-sigpipe: 710 files scanned (554 with pipefail), 291 baseline, 496 printf/echo baseline, 4 new
NOT ok - the kit tree is clean
Verdict: RED, as expected

## Green runs (this branch)

Command: bash tests/test-pipefail-sigpipe-lint.sh   # new suites + lowered baselines
Exit: 0
Output:
test-pipefail-sigpipe-lint.sh: 13 passed, 0 failed
Verdict: PASS

Command: for i in 1 2 3 4 5; do nice -n 10 bash tests/test-modules-table.sh; done
Exit: 0
Output:
5 of 5 runs exit 0, each: == 66 passed, 0 failed ==
Verdict: PASS

Command: for i in 1 2 3 4 5; do nice -n 10 bash tests/test-mktemp-template-guard.sh; done
Exit: 0
Output:
5 of 5 runs exit 0, each: === 11 passed, 0 failed ===
Verdict: PASS

Assertion counts match master: 66 for test-modules-table and 11 for test-mktemp-template-guard. The old code is also green at low load (66 and 11), which is why the controls force the race instead of waiting for it.

## Rollback

Revert the merge commit. Every change is under `tests/` and `docs/verification/`; no shipped code moves.
