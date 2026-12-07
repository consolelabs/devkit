# Verification: wrap commit-message hygiene

## Green run

Command: `/bin/bash tests/test-wrap-commit-hygiene.sh`
Exit: 0
Output:
test-wrap-commit-hygiene: 93 passed, 0 FAILED

Command: `bash tests/test-bash32-parse.sh`
Exit: 0
Output:
test-bash32-parse: PASS under /bin/bash (3.2) (275 shipped shell files parsed; wrap session and report-lint runtime verified)

Command: `bash tests/run-all.sh --changed --time` (plus `bash tests/run-all.sh --only test-wrap-sweep --time` after fixing omitted `title` in two `test-wrap-sweep.sh` fixtures)
Exit: 0
Output:
run-all: 59/60 passed + test-wrap-sweep ok (2/2) -> 60/60 suites passed, 0 skipped for missing tooling

Command: `shellcheck --norc -S warning tests/test-wrap-commit-hygiene.sh`
Exit: 0
Output:
(clean, 0 findings)

Command: `bash scripts/check.sh`
Exit: 0
Output:
Passed: 946 / 946
All meta tests passed.
check: all clear

## Negative controls

### Negative control 1: disable `_wrap_strip_ai_coauthors`

Temporarily replaced `_wrap_strip_ai_coauthors` in `lib/wrap/wrap-common.sh` with a pass-through (`cat`).

Command: `/bin/bash tests/test-wrap-commit-hygiene.sh`
Exit: 1
Verdict: RED
Output:
test-wrap-commit-hygiene: 83 passed, 10 FAILED

Restored `_wrap_strip_ai_coauthors` and re-ran `/bin/bash tests/test-wrap-commit-hygiene.sh`: 93 passed, 0 FAILED (GREEN).

### Negative control 2: disable `_wrap_validate_merge_title`

Temporarily replaced `_wrap_validate_merge_title` in `lib/wrap/wrap-common.sh` with `return 0`.

Command: `/bin/bash tests/test-wrap-commit-hygiene.sh`
Exit: 1
Verdict: RED
Output:
test-wrap-commit-hygiene: 39 passed, 54 FAILED

Restored `_wrap_validate_merge_title` and re-ran `/bin/bash tests/test-wrap-commit-hygiene.sh`: 93 passed, 0 FAILED (GREEN).
