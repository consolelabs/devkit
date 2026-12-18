# Verification: commit-format false-block fixes

Surface: headless, no visible surface.

The safety-gate and secrets-guard changes first built on this branch were dropped after three review rounds; both hooks equal master. This proof covers `hooks/commit-format.sh` only.

## Green run

Command: `bash tests/test-commit-format-false-blocks.sh`
Exit: 0
Output:
commit-format-false-blocks: 52 passed, 0 failed

Command: `bash tests/test-hooks.sh`
Exit: 0
Output:
Passed: 843 / 843
All tests passed.

Command: `bash tests/test-guard-hardening.sh`
Exit: 0
Output:
--- PASS=130 FAIL=0

Command: `bash tests/test-bash32-parse.sh`
Exit: 0
Output:
test-bash32-parse: PASS under /bin/bash (3.2) (286 shipped shell files parsed)

## Negative control (negctl)
Command: bash tests/test-commit-format-false-blocks.sh
Exit: 0 (green before mutation)
Output:
commit-format-false-blocks: 52 passed, 0 failed

Mutation: git checkout origin/master -- hooks/commit-format.sh
Changed: hooks/commit-format.sh
Exit: 1 (under mutation, RED expected)
Output:
commit-format-false-blocks: 12 passed, 40 failed

Restore: git checkout HEAD -- hooks/commit-format.sh
Exit: 0 (green after restore)
Verdict: PASS
