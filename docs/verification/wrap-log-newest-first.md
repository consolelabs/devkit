# Verification: wrap-log-newest-first

Branch: `fix/wrap-log-newest-first`.

`wrap log` wrote below the first `---`. When other writers add entries above that separator, it slides down the file and new entries land far from the top. `wrap log` now goes above the first dated entry in that case. `wrap check-title` exposes the existing merge title rule so a job can test a title before a PR exists.

## Run table

| Field | Value |
|---|---|
| Command: | `bash tests/test-wrap-log.sh; bash tests/test-wrap-cli.sh; bin/test-affected --base origin/master` |
| Exit: | 0 |
| Verdict: | PASS |

Output:

```
test-wrap-log: all 141 passed
test-wrap-cli: all 110 passed
test-affected: 39 suites, exit 0
```

## Negative control

The same two test files against the code before the change:

```
FAIL log: entries above the --- keep the new entry at the top, not below the ---
test-wrap-log: 140 passed, 1 FAILED of 141
FAIL check-title refuses a phase token, exit 1
test-wrap-cli: 103 passed, 7 FAILED of 110
```

Real flow, a scratch clone with the separator at line 183 and its real pre-commit hook: the old `wrap log` line was refused (`BLOCKED: LAB_LOG entry order`), the new one was accepted.
