# Verification: wrap-log-newest-first

Branch: `fix/wrap-log-newest-first`.

`wrap log` wrote below the first `---`. When other writers add entries above that separator, it slides down the file and new entries land far from the top. `wrap log` now goes above the first dated entry in that case. `wrap check-title` exposes the existing merge title rule so a job can test a title before a PR exists.

## Green run

```text
Command: bash tests/test-wrap-log.sh
Exit: 0
Output: test-wrap-log: all 141 passed

Command: bash tests/test-wrap-cli.sh
Exit: 0
Output: test-wrap-cli: all 110 passed

Command: bin/test-affected --base origin/master
Exit: 0
Output: 39 suites run, none failed
```

## Negative control

The same two test files against the code before the change:

```text
Command: bash tests/test-wrap-log.sh
Exit: 1
Output:
FAIL log: entries above the --- keep the new entry at the top, not below the ---
test-wrap-log: 140 passed, 1 FAILED of 141
Verdict: RED

Command: bash tests/test-wrap-cli.sh
Exit: 1
Output:
FAIL check-title refuses a phase token, exit 1
test-wrap-cli: 103 passed, 7 FAILED of 110
Verdict: RED
```

Real flow, a scratch clone with the separator at line 183 and its real pre-commit hook: the old `wrap log` line was refused (`BLOCKED: LAB_LOG entry order`), the new one was accepted.
