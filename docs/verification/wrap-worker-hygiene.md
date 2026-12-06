# Verification: wrap-worker-hygiene

Wave 1 PR 1B. Track A: four wrap hygiene fixes (fresh child worktree grace, `SAFE
contained` for `pull/<N>/head` snapshots of merged PRs, aged zero-commit husk
branch cleanup, idle zero-commit worktree cleanup). Track B1: mutating wrap verbs
serialize on the shared per-repo lock, parser exit-64 fixes, sha1 mark keys,
archive-unmerged idempotent retry, `_start_carry` stash-drop check. Review wave:
the husk moved-off reflog check no longer SIGPIPEs under `pipefail` (capture +
`case`), the stale-lock reclaim note moved to stderr (stdout carries only the
worktree path), lock dirs release on EXIT/INT/TERM/HUP via armed traps
(`trap -p` phantom-EXIT guard for subshells), and the lock parks across `gh` CI
waits (`_ci_checks_wait` and land's manual loop) so a second worker's `wrap
start` is not starved.

## Green run

```text
Command: bash tests/test-wrap-worker-hygiene.sh
Exit: 0
Output: test-wrap-worker-hygiene: all 25 passed

Command: bash tests/test-wrap-fresh-guard.sh
Exit: 0
Output: test-wrap-fresh-guard: all 77 passed

Command: for t in test-wrap-apply test-wrap-sweep test-wrap-merge test-wrap-land \
           test-wrap-start test-wrap-session test-wrap-cli test-wrap-sweep-lock \
           test-bash32-parse; do bash tests/$t.sh; done
Exit: 0
Output:
test-wrap-apply: all 469 passed
test-wrap-sweep: all 67 passed
test-wrap-merge: all 288 passed
test-wrap-land: all 894 passed
test-wrap-start: all 143 passed
test-wrap-session: all 201 passed
test-wrap-cli: all 106 passed
test-wrap-sweep-lock: all 25 passed
test-bash32-parse: PASS under /bin/bash (3.2) (275 shipped shell files parsed)

Command: bash scripts/check.sh
Exit: 0
Output:
=== Results ===
Passed: 946 / 946
All meta tests passed.
check: all clear
```

Read-only dry run on a real multi-worktree repo (`bin/wrap apply`, no `--apply`):
29 aged zero-commit husks listed `[DRY-RUN] delete ... (fresh husk: tip on
origin/main, idle >= 60m, ...)`, 11 merged-PR snapshot branches listed for
deletion, four younger fresh branches kept with
`SKIP ... fresh branch, no own commits and no merged PR (leave it)`, exit 0, and
the shared per-repo lock acquired and released cleanly.

## Negative control

`tests/test-wrap-fresh-guard.sh` carries the built-in control: the same labeled
fixture scored through a kit copy whose freshness/husk/idle reads are reverted.
Every guard-dependent `keep` row becomes a false deletion, counted in both apply
and sweep mode:

```text
PASS negative control (apply): fresh origin-head is a false deletion
PASS negative control (apply): fresh upstream-alias is a false deletion
PASS negative control (apply): fresh ff-upstream is a false deletion
PASS negative control (apply): fresh ff-fetchhead is a false deletion
PASS negative control (apply): all 20 guard-dependent cases are counted
PASS negative control (sweep): scorer exits non-zero
PASS negative control (sweep): all 20 guard-dependent cases are counted
```

Verdict: RED, as expected.

`tests/test-wrap-worker-hygiene.sh` covers the lock and parser controls:
`merge --pr` trailing/flag-shaped/`--pr --apply`, `apply --own/--under/--tips-file`
flag-shaped values, `--verify` trailing and `sweep --unknown`/`--no-fetch --apply`
all exit 64; foreign-lock refusals (apply exit 2, start exit 1, sweep
`skipped=locked` non-blocking); nested same-key acquire/release keeps the outer
lock; slash-colliding mark dirs hash to distinct sha1 keys; archive-unmerged
retry is idempotent. Before the acquire-subshell and stderr-redirect fixes this
suite hung/refused in the lock handshake; after them it is green end to end.
