# Verification: quality-guards-flake-lint-dedupe

Three guard fixes. (1) `tests/test-job-count.sh` ran its real suites against the shared checkout, so a parallel sibling suite could read as a disturbance; they now run from a private clone. (2) The sigpipe ratchet scanned only `lib|hooks|scripts|bin`; it now also scans `tests/` (the `lib/*/tests/` suites were already under `lib/`), with the 237 existing sites baselined and `{ trap '' PIPE; ...; } | grep -q` lines exempt. (3) `scripts/pr-merge.sh` judged every run in `statusCheckRollup`; it now judges only the latest run of each check by start time, so a cancelled older `pr-shape` no longer blocks a green PR.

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
PASS=8 FAIL=0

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
