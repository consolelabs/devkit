# Verification: codex-hook-approval

`lib/codex/approve.sh` pins Codex to one devkit commit and approves the 12 `kit@devkit` hooks only when every installed file equals git at that commit. Spec: `docs/specs/SPEC-436-codex-hook-approval.md`.

## Green run

```text
Command: bash tests/test-codex-approve.sh
Exit: 0
Output:
test-codex-approve: 74 passed, 0 failed
```

## Real Codex run

Codex 0.177.3 with a throwaway `CODEX_HOME`, the plugin installed from GitHub, `master` at `8beae955`. A line such as `12 trusted` is what a fresh `codex app-server` reports through `hooks/list`, 20 seconds after it starts.

```text
Command: approve.sh in a sandbox CODEX_HOME, real codex and GitHub
Exit: as shown per step
Output:
### pinned to an OLDER master commit, then two Codex starts
$ approve.sh update c53c8e42
approve: Codex is pinned to devkit c53c8e42
approve: 2463 files match consolelabs/devkit at c53c8e42; hooks: 12 modified
approve: 12 kit@devkit hooks approved; restart any open Codex session
exit 0
  12 trusted
installed c53c8e42
  12 trusted
installed c53c8e42
### same approvals, pin removed, one Codex start (the bug)
  12 modified
installed 8beae955
$ approve.sh check
approve: 2464 files match consolelabs/devkit at 8beae955; hooks: 12 modified
approve: warning: Codex is not pinned, so the next devkit commit voids this; run: approve.sh update 8beae9553bf34b348a8a7f75920c80c772cec80a
approve: REFUSED: some hooks are not approved; run approve.sh
exit 1
### fixed
$ approve.sh update master
approve: Codex is pinned to devkit 8beae955
approve: 2464 files match consolelabs/devkit at 8beae955; hooks: 12 modified
approve: 12 kit@devkit hooks approved; restart any open Codex session
exit 0
  12 trusted
installed 8beae955
### one installed hook file changed
$ approve.sh 
approve:   differs from git: hooks/safety-gate.sh
approve: REFUSED: installed files do not match consolelabs/devkit at 8beae955
exit 1
  12 modified
installed 8beae955
### extra file
$ approve.sh update c53c8e42
approve: Codex is pinned to devkit c53c8e42
approve: 2463 files match consolelabs/devkit at c53c8e42; hooks: 12 modified
approve: 12 kit@devkit hooks approved; restart any open Codex session
exit 0
$ approve.sh 
approve:   differs from git: hooks/extra.sh
approve: REFUSED: installed files do not match consolelabs/devkit at c53c8e42
exit 1
  12 modified
installed c53c8e42
### unmerged PR head
$ approve.sh update 3097f9181148bad348c722b9bdf114fe052646f9
approve: REFUSED: commit 3097f918 is not on consolelabs/devkit master
exit 1
### newest release tag
$ approve.sh update
approve: REFUSED: commit 368b9e6a names its marketplace 'dwarves-marketplace', not devkit; pick a later one
exit 1
```

The second block is the bug: with no pin, one Codex start moved the plugin to the newest commit and all 12 approvals became `modified`.

## Negative control

Installed files: the `one installed hook file changed` and `extra file` blocks above. The command refuses with exit 1 and a fresh Codex still reports the 12 hooks as `modified`, not approved.

The code: each check removed in turn with `scripts/negctl.sh`.

```text
Command: bash scripts/negctl.sh "bash tests/test-codex-approve.sh" "<sed that removes the check in lib/codex/approve.sh>"
Exit: 0
Output:
file compare removed:     58 passed, 16 failed   Verdict: RED, as expected
master check removed:     68 passed, 6 failed    Verdict: RED, as expected
swap check removed:       71 passed, 3 failed    Verdict: RED, as expected
restored:                 74 passed, 0 failed
```

## Old marketplace name

```text
Command: codex plugin marketplace upgrade   (sandbox, installed as dwarves-marketplace from v2.4.0, ref removed)
Exit: 1
Output:
Failed to upgrade marketplace `dwarves-marketplace`: upgraded marketplace name `devkit` does not match configured marketplace `dwarves-marketplace`

Command: codex plugin marketplace add consolelabs/devkit
Exit: 0
Output:
Marketplace `dwarves-marketplace` is already added from https://github.com/consolelabs/devkit.git.
```

The remove-then-add steps in `docs/reference/install.md` were run after this and ended with 12 trusted hooks.

## Not verified here

The two live machines are changed after the merge, from the merged code; that proof goes on the PR.

## Rollback

`codex plugin marketplace remove devkit`, then add it again: Codex follows `master` as before, and the hooks need approval in `/hooks`.
