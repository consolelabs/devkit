# Verification: wrap-sweep-detached-worktrees

Enhances `wrap apply --worktrees` and `wrap sweep --apply --worktrees` to remove clean, unlocked, idle detached-HEAD worktrees whose HEAD and reflog commits are reachable from `refs/remotes/origin/<default>`, a local/remote/tag ref, or a merged PR head into `<default>`, invoking the `wrap.workspace_rm` cleanup hook on removal. Dirty, locked, busy, fresh (idle < 60m in unscoped sweeps), sequencer/bisect, unmerged, and unmerged-reflog detached-HEAD worktrees are preserved.

## Green run

```text
Command: bash tests/test-wrap-detached-sweep.sh
Exit: 0
Output: test-wrap-detached-sweep: all 47 passed

Command: bash tests/test-pipefail-sigpipe-lint.sh && bash tests/test-mktemp-cleanup.sh && bash tests/test-operator-pin.sh
Exit: 0
Output:
pipefail-sigpipe: 236 files scanned (164 with pipefail), 24 baseline, 0 new
test-pipefail-sigpipe-lint.sh: 5 passed, 0 failed
PASS: 265 shell files scanned, 246 mktemp sites, 32 baselined, 0 new unguarded
operator-pin: 4 passed, 0 failed

Command: bash tests/test-shared-lookups.sh && bash tests/test-suppression-creep.sh && bash tests/test-meta.sh
Exit: 0
Output:
test-shared-lookups: all 15 passed
test-suppression-creep.sh: 5 passed, 0 failed
Passed: 971 / 971
All meta tests passed.

Command: bash tests/test-bash32-parse.sh
Exit: 0
Output: test-bash32-parse: PASS under /bin/bash (3.2) (278 shipped shell files parsed; wrap session and report-lint runtime verified)

Command: bash tests/run-all.sh --only test-wrap-apply --time
Exit: 0
Output:
test-wrap-apply-ignored                        ok (76s)
test-wrap-apply                                ok (224s)

Command: bash tests/run-all.sh --only test-wrap-sweep --time
Exit: 0
Output:
test-wrap-sweep-lock                           ok (16s)
test-wrap-sweep                                ok (47s)

Command: bash tests/run-all.sh --only test-wrap-fresh-guard --time
Exit: 0
Output:
test-wrap-fresh-guard                          ok (103s)

Command: bash tests/run-all.sh --only test-wrap-ladder --time
Exit: 0
Output:
test-wrap-ladder                               ok (24s)

Command: bash tests/run-all.sh --only test-branch-merged --time
Exit: 0
Output:
test-branch-merged-callers                     ok (26s)
test-branch-merged                             ok (2s)

Command: bash scripts/check-no-tenant-leak.sh && bash scripts/secret-scan.sh
Exit: 0
Output:
check-no-tenant-leak: PASS (2445 tracked files, 0 leaks)
secret-scan: 2454 tracked files, no secret found
```

## Negative control (RED -> GREEN)

In an isolated temp copy of `lib/`, `bin/`, `defaults/`, and `tests/`, the detached-HEAD dispatch in `lib/wrap/wrap-apply.sh` (`_apply_detached_worktree`) was reverted to the previous unconditional `SKIP ${wt}: detached HEAD (removal could orphan the commit)` line, and `tests/test-wrap-detached-sweep.sh` was run against it:

```text
Command: bash "$NEG/tests/test-wrap-detached-sweep.sh"
Exit: 1
Output:
  FAIL ancestor dry-run prints WOULD remove
  FAIL ancestor apply logs removal
  FAIL ancestor apply removes worktree directory
  FAIL ancestor apply triggers wrap.workspace_rm hook once
  FAIL ancestor apply passes worktree and repo to workspace_rm
  FAIL sweep removes detached worktree
  FAIL sweep JSON records removed detached worktree with workspace_rm=ok and deleted_tip
  FAIL sweep triggers workspace_rm hook once
  FAIL merged PR head dry-run prints WOULD remove
  FAIL merged PR head worktree is removed
  FAIL merged PR head sweep JSON records pr=42, pr_state=MERGED, workspace_rm=ok
  FAIL merged PR head triggers workspace_rm hook once
  FAIL locked detached worktree skipped as locked
  FAIL fresh detached worktree skipped inside 60m grace
  FAIL bisect detached worktree skipped
  FAIL busy detached worktree skipped as busy
  FAIL --own apply removes named fresh detached worktree
test-wrap-detached-sweep: 23 passed, 17 FAILED of 40
```

Verdict: RED (17/40 failed) with the unconditional skip restored; GREEN (40/40 passed) with the fix in place.
