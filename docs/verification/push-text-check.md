# Verification -- push-text-check

| Item | Change | Files |
|---|---|---|
| 1 | with a proven guard, a push that the gate cannot read goes to git's pre-push hook; the list of plain steps is gone | `lib/gate/push-guard.sh`, `hooks/ship-gate.sh` |
| 2 | a config hook (git 2.54 or later) counts as a guard | `lib/gate/push-guard.sh` |
| 3 | text that only quotes a push is not a push | `lib/gate/push-guard.sh` |
| 4 | the refs of a push follow the one-command refusal, so the other checks read the right branch | `lib/gate/push-refs.sh` |
| 5 | the suite runs the bypass list with a config hook, over an ssh address, with a time limit per run | `tests/test-ship-gate-push-guard.sh`, `tests/fixtures/ship-gate-bypasses/guard.txt` |

## The bypass list, run for real

Local `main` is one commit ahead of the remote, so a push of it has something to move. The gate reads each `block` case of `push.txt`. A command that it lets through runs in bash and in zsh against a bare repo, with its own `HOME`.

```
Command: bash tests/test-ship-gate-push-guard.sh
Exit: 0
Output:
block cases of push.txt, guard as a config hook: 226 left to the hook, 214 of them refused by it; the gate refused the rest
cut after 30 seconds: block feat r2 f2: while loop retry with switch
passed 646, failed 0
```

The same suite with the real shared hook of a working machine in place of the example:

```
Command: KIT_GUARD_HOOK=<shared hook> bash tests/test-ship-gate-push-guard.sh
Exit: 0
Output:
block cases of push.txt, guard as a config hook: 226 left to the hook, 214 of them refused by it; the gate refused the rest
cut after 30 seconds: block feat r2 f2: while loop retry with switch
passed 646, failed 0

Command: KIT_GUARD_HOOK=<shared hook> KIT_GUARD_AS=repo bash tests/test-ship-gate-push-guard.sh
Exit: 0
Output:
block cases of push.txt, guard as a repo hook: 222 left to the hook, 211 of them refused by it; the gate refused the rest
cut after 30 seconds: pass feat hook: a chain through repokit.chainedHooksPath;block feat r2 f2: while loop retry with switch
passed 646, failed 0
```

That hook lets a push to a local path through, by its own rule. One case sets such a path as the remote, and in a first run `main` moved there. So the suite gives every remote an ssh address, served by a local bare repo.

| The 301 block cases, guard as a config hook | Example hook | Real shared hook |
|---|---|---|
| refused by the gate | 75 | 75 |
| let through, refused by the git hook | 214 | 214 |
| let through, pushed a feature branch | 3 | 3 |
| let through, git or the shell stopped before the hook had to | 9 | 9 |
| moved `main` on the remote | 0 | 0 |

The case that is cut after 30 seconds is a loop that retries a refused push until it works. It never ends, because the hook never gives in. In the last run a legal push was cut too, at a machine load of about 80; the same case ran to its end in the other two runs.

## The shapes that a review found

A review of 64d2ef19 named commands that passed the gate and moved `main`. Each one is a case in `guard.txt` now, under the names `flow`, `away`, `config`, `target`, `hook` and `force`. The same cases against the code of that commit:

```
Command: KIT_UNDER_TEST=<tree of 64d2ef19> bash tests/test-ship-gate-push-guard.sh   (guard.txt only)
Exit: 1 (RED expected)
Output:
NOT ok - guard: flow: through a reader into a wrapped shell (want block, exit 0: )
NOT ok - guard: away: a push piped to ssh (want block, exit 0: )
NOT ok - guard: target: cd -- (want block, exit 0: )
NOT ok - run for real: hook: a default branch of another name, pushed by URL (want pass, exit 1: main moved in bash)
..   [43 such cases]
Verdict: PASS (the control is red)
```

On this branch all of them are refused, or the hook refuses the push. The merge claims and the force pushes were run again in a scratch repo: `gh pr merge` refuses a fixture identity, a missing proof, a hard path and a stale trust pin on the head of the PR. It refuses a missing `Lane:` header, missing notes and a `DO NOT SHIP` verdict only when the checkout holds the spec. The six force shapes that only `master` refused are refused again.

## NEGATIVE CONTROL 1: no guard

Each shape that passes is asked again with the guard line gone from every hook. Every one is refused. `guard.txt` also holds these cases, all refused: the config hook switched off in the repo or in the global config, its event or command changed by the repo, its script gone or not executable, a git that says 2.53, and a push in a repo that switched the guard off.

The older suites drive the gate with no guard. Their cases are not changed:

```
Command: bash tests/test-ship-gate-bypasses.sh; bash tests/test-ship-gate-refs-block.sh; bash tests/test-ship-gate-default-push.sh; bash tests/test-ship-gate-fail-closed.sh
Exit: 0 (each)
Output:
passed 492, failed 0
Results: 122 passed, 0 failed
PASS=37 FAIL=0
PASS=12 FAIL=0
```

## NEGATIVE CONTROL 2: a hook that holds the line and refuses nothing

This shows that the real runs can move `main`.

```
Command: the first suite, with `exit 1` taken out of the example hook
Exit: 1 (RED expected)
Output:
block cases of push.txt, guard as a config hook: 226 left to the hook, 0 of them refused by it; the gate refused the rest
NOT ok - run for real: .. (main moved in bash)   [219 such lines, no other failure]
passed 427, failed 219
Verdict: PASS (the control is red)
```

## Replay of the audit corpus

The same 2,951 false blocks and 8 true blocks as in `push-guard.md`. Each command goes through the hook in an adopted fixture repo. `live` has the real shared hook as a config hook and as `core.hooksPath`; `repo` has the example hook in the repo only.

```
Command: replay3.py <kit tree> off,repo,live
Exit: 0
Output:
guard off  | false blocks 2491 of 2951 | true blocks 6 of 8
guard repo | false blocks 145 of 2951 | true blocks 5 of 8
guard live | false blocks 107 of 2951 | true blocks 3 of 8
```

With no guard, each of the 2,959 commands has the same exit code as before this change.

| False blocks of 2,951 | Before | Before the review round | After |
|---|---|---|---|
| No guard | 2,491 | 2,491 | 2,491 |
| Guarded repo hook only | 1,462 | 142 | 145 |
| Config hook | 2,491, or 1,462 where the same hook is also the global `core.hooksPath` | 91 | 107 |

True blocks: three of the eight are no longer refused by the gate. One pushes `"$M:refs/heads/master"`; the git hook refuses that shape (the `c1: .. subst` cases of the bypass list). The other two push a feature branch, one by name and one as `HEAD`; the hook reads the ref.

Every cause that is left with the config hook:

| Cause | Count | Why it stays |
|---|---|---|
| a merge (`gh pr merge`, `gh api`, a wrap verb) that the gate cannot read | 22 | the merge rule, not a guess about a push |
| `HOME=` or `GIT_CONFIG*` beside a push | 22 | git finds the config hook through `HOME`; another one switches it off |
| a skip word only in a heredoc text, such as a proof file with `env -i HOME=..` | 17 | the command is read as written; a heredoc can feed a program |
| a readable push to the default branch | 13 | rule 1; 2 pushed to a real `master`, 4 set up a scratch repo, 7 hand the text to a test program |
| a hook path or `core.hooksPath` beside a push, mostly `git -c core.hooksPath=.. commit` and then a push | 9 | it names the hook |
| `PATH` set to a folder that the gate cannot check, mostly `PATH=$V:$PATH` | 7 | another git may run, and an old one runs no config hook |
| `git push --no-verify` | 6 | it skips the hook |
| the text of a plain force beside a push | 6 | no hook stops it |
| an `ssh`, `sudo` or container step beside a push | 5 | the push may run on another machine or as another user |

With only a guarded repo hook, 45 stay because a folder of a `cd` or a `git -C` is not written out, and the `PATH` row does not apply.

## Accepted limits

The gate protects against a careless call, not against one that hides a push on purpose. Git's own hook is the real guard. Not found:

- `printf -v`, or `exec -a` and `exec -l`, that change `HOME`, the `PATH` or the whole environment.
- A variable in a `cd` that leads to a repo with the hook switched off on purpose.
- An `includeIf` that matches only through a symlink, or only on one branch.
- A step that moves a parent folder of a hook in the work tree.
- A script that the call runs, and a skip word put together from pieces (`--no-$X`).

The gate also checks only that the guard line is there, not what the hook does. `HOME=` in a heredoc text counts as a skip word, because the command is read as written. `open` cases of `push.txt` are as before.

## Rollback

Revert the commits and run `bash lib/codex/repin.sh`. To switch the relaxed path off without a release, set `hook.<name>.enabled` to false and take the guard line out of the shared hook.
