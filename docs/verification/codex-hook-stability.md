# Codex hook stability

Codex 0.177.3 hashes the whole plugin, including the Git index. The [negative control](../implementation-notes/codex-hook-stability-handoff.md) shows the hash changing after a status query even though every tracked file still matches.

## Regression

```text
Command: bash tests/test-codex-approve.sh
Exit: 0
Output:
test-codex-approve: 118 passed, 0 failed
```

Before the fix the new tests failed on both initial approval and update. The fixture forces Git to rewrite a real index against the approved worktree and checks the bytes changed. It restores the Git directory to test refusal, then approves a reinstall. A changed hook still fails with no trust writes.

## Negative control

In isolated copies, replace only `lib/codex/approve.sh` and `lib/codex/bundle.py` with their versions from master at `94d007d0`. The first run uses the test file at `ff80909f`. The second adds the two post-move race cases. Both runs show the same three failures.

```text
Command: bash tests/test-codex-approve.sh (test at ff80909f)
Exit: 1
Output:
  FAIL check refuses a mutable index: says why (no '.git in plugin folder')
  FAIL Git metadata moved outside the approved folder
  FAIL update left Git metadata
test-codex-approve: 102 passed, 3 failed
Command: bash tests/test-codex-approve.sh (current test)
Exit: 1
Output:
  FAIL check refuses a mutable index: says why (no '.git in plugin folder')
  FAIL Git metadata moved outside the approved folder
  FAIL update left Git metadata
test-codex-approve: 108 passed, 3 failed
Verdict: RED, as expected
```

Restore both files. In a third copy, prefix only the hash comparison in `verify_bundle` with `[ "$#" -eq 0 ] ||`. This keeps the pre-move check and skips the final comparison. The restored guard now fools the mutant into writing trust. The guard changed after hashing still fails the independent Git blob check.

```text
Command: bash tests/test-codex-approve.sh (final hash comparison skipped)
Exit: 1
Output:
  FAIL post-move: guard restored after hashing: refused (want '1', got '0')
  FAIL post-move: guard restored after hashing: says why (no 'changed while it was being checked')
  FAIL post-move: guard restored after hashing: nothing written (want '0', got '1')
test-codex-approve: 115 passed, 3 failed
Verdict: RED, as expected
```

## Isolated Codex home

Two app-server starts without the copied Git directory listed 12 hooks and left the install record inode and pin unchanged. A marketplace upgrade recreated Git metadata. Starting with this copy, approval moved the metadata aside. Two same-pin updates kept all 12 trusted. Changing pins and reinstalling exercised fresh copies.

```text
Command: bash lib/codex/approve.sh update 8beae955
Output:
approve: Codex is pinned to devkit 8beae955
approve: 12 kit@devkit hooks approved; restart any open Codex session
Command: bash lib/codex/approve.sh update master
Output:
approve: Codex is pinned to devkit 94d007d0
approve: 12 kit@devkit hooks approved; restart any open Codex session
Command: codex plugin add kit@devkit --json && bash lib/codex/approve.sh && bash lib/codex/approve.sh check
Exit: 0
Output:
approve: 2470 files match consolelabs/devkit at 94d007d0; hooks: 12 trusted
```

## Two live installs

Backed up each config and plugin, then ran approval on the existing full pin. Plain `git status --porcelain` in each plugin exited 128 because no repository remained. Forced a refresh against the plugin directory using a copy of the saved index. The index changed from 283031 to 213991 bytes on each host. Git ignores missing paths here because Codex omits the skills symlink.

```bash
GIT_INDEX_FILE="$index_copy" git -C "$root" --git-dir="$saved_git" --work-tree="$root" update-index --index-version=4 --ignore-missing --really-refresh
```

| Check | Mini | Air |
|---|---|---|
| Trusted before refresh, after refresh, after turn | 12, 12, 12 | 12, 12, 12 |
| Fresh shell turn running `echo devkit-hook-proof` | exit 0 | exit 0 |
| Completed devkit PreToolUse / Stop | 7 / 3 | 7 / 3 |
| Failed devkit hooks | 0 | 0 |
| Altered safety-gate.sh in isolated copy | refused, exit 1 | refused, exit 1 |

The laptop also reported two failures from another plugin. Its approvals stayed unchanged. Open sessions can keep stale approvals until restarted.
