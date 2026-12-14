# Verification: quality-guards-flake-lint-dedupe

Three guard fixes. (1) `tests/test-job-count.sh` ran its real suites against the shared checkout, so a parallel sibling suite could read as a disturbance; they now run from a private clone. (2) The sigpipe ratchet scanned only `lib|hooks|scripts|bin`; it now also scans `tests/` (the `lib/*/tests/` suites were already under `lib/`), with the 237 existing sites baselined and `{ trap '' PIPE; ...; } | grep -q` lines exempt. (3) `scripts/pr-merge.sh` judged every run in `statusCheckRollup`; it now judges only the latest run of each check by start time, so a cancelled older `pr-shape` no longer blocks a green PR. The latest run is picked by an array sort key (start time, zero time as unset, a non-green entry beats a green one on a tie, a non-green entry with no time is newest) inside groups keyed by type, workflow and name, so a failing or pending check is never masked.

`scripts/pr-merge.sh` is an MRG-06 harness path: the merge needs a second maintainer's approval on the head commit.

## Green run

```text
Command: bash tests/test-pr-merge-dedupe.sh
Exit: 0
Output:
ok - older CANCELLED pr-shape + newer SUCCESS pr-shape is allowed
ok - NC: older SUCCESS + newer FAILURE is refused
ok - NC: older SUCCESS + newer IN_PROGRESS is refused as not green
ok - NC: a FAILURE on a distinct check name is refused and names it
ok - StatusContext: older FAILURE + newer SUCCESS on one context is allowed
ok - --wait: a superseded in-progress run is not waited on
ok - NC: --wait on a newer in-progress run times out
ok - NC: without the dedupe the superseded CANCELLED run blocks the merge
(+12 mask regressions, each refused: ts_less_ok_vs_fail[_rev], zero_ok_vs_fail, typed_ok_vs_status_fail, typed_status_fail_first, queued_newer_start, queued_unset_start[_first], queued_no_fields, same_second_ok_fail, same_second_fail_ok, same_second_pending_ok)
PASS=20 FAIL=0

Command: (the same suite against the previous pr-merge.sh, from a temp tree)
Exit: 1
Output: PASS=13 FAIL=7 (timestamp-less SUCCESS, CheckRun vs StatusContext, queued with unset start, same-second SUCCESS + FAILURE, same-second pending: all masked by the old code)

Command: bash tests/test-pr-merge-gh-stderr.sh
Exit: 0
Output: test-pr-merge-gh-stderr: 45 passed, 0 FAILED of 45

Command: bash tests/test-pipefail-sigpipe-lint.sh
Exit: 0
Output:
pipefail-sigpipe: 683 files scanned (531 with pipefail), 261 baseline, 0 new
test-pipefail-sigpipe-lint.sh: 6 passed, 0 failed

Command: bash tests/test-job-count.sh   (3 runs in parallel, while a loop refreshed .git/index each second)
Exit: 0
Output: PASS=11 FAIL=0 (all three runs)

Command: bash scripts/check.sh
Exit: 0
Output: check: all clear
```

## Negative control

```text
Command: printf '#!/usr/bin/env bash\nset -uo pipefail\ngit ls-files | grep -q x\n' > tests/zz-planted.sh; git add tests/zz-planted.sh; bash tests/test-pipefail-sigpipe-lint.sh
Exit: 1
Output: tests/zz-planted.sh:3: pipefail SIGPIPE risk (| grep -q; use <<<, capture+case, or # pipefail-ok: <reason>): git ls-files | grep -q x
```

Verdict: RED (the planted `| grep -q` under tests/ fails the lint, as the negative control must)

The planted file was removed after the run. The pr-merge controls (newer FAILURE, newer IN_PROGRESS, distinct failing check, the no-dedupe stand-in) are in the run table above.
