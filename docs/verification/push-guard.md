# Verification -- push-guard

| Item | Change | Files |
|---|---|---|
| 1 | plain steps may stand beside a push when git's own pre-push hook is guarded | `lib/gate/push-guard.sh`, `hooks/ship-gate.sh` |
| 2 | the parser hands out the steps it already split; a redirect with no command is a step now | `lib/gate/push-refs.sh` |
| 3 | a push with `--no-verify` is refused in every repo with a guarded hook | `lib/gate/push-refs.sh`, `hooks/ship-gate.sh` |
| 4 | the guard line, the chain line and an example hook | `lib/gate/README.md` |
| 5 | a suite that runs the bypass list for real against a guarded repo | `tests/test-ship-gate-push-guard.sh`, `tests/fixtures/ship-gate-bypasses/guard.txt` |

## The bypass list, with the guard on

The suite installs the example hook from `lib/gate/README.md`. Local `main` is one commit ahead of the remote, so a push of it has something to move. The gate reads each `block` case of `push.txt`. A command that it lets through is run for real, in bash and in zsh, against a bare repo.

```
Command: bash tests/test-ship-gate-push-guard.sh
Exit: 0
Output:
block cases of push.txt: 19 left to the hook, 18 of them refused by it; the gate refused the rest
passed 464, failed 0
```

| The 301 block cases | Count |
|---|---|
| refused by the gate | 282 |
| let through, refused by the git hook | 18 |
| let through, pushed a new feature branch | 1 |
| moved `main` on the remote | 0 |

The last one is `git switch -q -c feat/new && git commit .. && git push -u origin HEAD`, a legal push that the old gate refused.

Without a guard, every `block` case is still refused. That is the older suite, unchanged in its cases:

```
Command: bash tests/test-ship-gate-bypasses.sh
Exit: 0
Output:
passed 492, failed 0
```

## NEGATIVE CONTROL 1: the guard line is gone

```
Command: bash lib/gate/negctl.sh "$PWD" "bash tests/test-ship-gate-push-guard.sh" "<delete the guard line from the example hook>"
Exit: 0 (green before mutation)
Output:
passed 464, failed 0
Changed: lib/gate/README.md
Exit: 1 (under mutation, RED expected)
Output:
NOT ok - guard: hook: the shared hook in the global hooks path (want pass, exit 2: BLOCKED: ship-gate. ..)
NOT ok - guard: skip: --no-verify alone (want block, exit 0: )
passed 415, failed 26
Restore: git checkout HEAD -- lib/gate/README.md
Exit: 0 (green after restore)
Verdict: PASS
```

The suite also removes the line inside the run: each everyday shape that passes is asked again without it, and each one is refused.

## NEGATIVE CONTROL 2: a hook that holds the line and refuses nothing

This shows that the real runs can move `main`.

```
Command: the same suite, with `exit 1` taken out of the example hook
Exit: 1
Output:
block cases of push.txt: 19 left to the hook, 0 of them refused by it; the gate refused the rest
NOT ok - run for real: c2: on main: switch fails, push origin HEAD (want pass, exit 1: main moved in bash)
NOT ok - run for real: r2 f1: on main: checkout HEAD, then push (want pass, exit 1: main moved in bash)
passed 424, failed 18
```

It ran before the last 22 checks were added, so its total is 442.

## Replay of the audit corpus

Every blocked ship-gate command of 30 days with its text: 2,951 that the audit labelled false and 8 true. Each one goes through the hook in an adopted fixture repo on a feature branch. Paths of past checkouts become the fixture repo, and redirects into a past `/tmp` folder go to a folder that exists.

```
Command: replay.py <kit tree> (each command without and with the guard line)
Exit: 0
Output:
guard line off | false blocks 2491 of 2951 | true blocks 6 of 8
guard line on  | false blocks 1462 of 2951 | true blocks 6 of 8
```

The 1,030 cleared commands again, on the final code, which added refusals after that run:

```
Command: replay2.py <kit tree at the head of this branch>
Exit: 0
Output:
guard line on | false blocks 0 of 1030 | exits {0: 1030}
```

One false block is new with the line on: a push with `--no-verify`. So 2,491 - 1,030 + 1 = 1,462.

What still blocks, by the first cause found:

| Cause | Count | Example |
|---|---|---|
| a variable or `VAR=` in a step beside the push | 543 | `CHECK_PR_BODY='Closes #1' git push -u origin fix/x` |
| a script or program beside the push | 180 | `cd repo && bash scripts/check.sh; git push origin fix/x` |
| the parser gives no answer, mostly a search that quotes a push | 140 | `rg -n "gh pr create" hooks/ship-gate.sh` |
| a wrapper, a loop or script text around the push | 126 | `nice -n 10 git push -u origin fix/x` |
| a variable or `$(..)` in the push itself | 115 | `git push origin "HEAD:$B"` |
| an agent message that quotes a push | 110 | `orca orchestration ask --question ".. git push .."` |
| a plain tool that is not on the list | 76 | `git push -u origin ci/x 2>&1 \| rg -v hint` |
| the text names a skip word | 45 | `HOME=/tmp/h git push -u origin chore/x` |
| the branch is not in the fixture repo | 36 | `git push -u origin wrasse` |
| a push to the default branch | 14 | a script text with `git push origin main` |
| other: a redirect into the repo, a late `cd`, `git remote`, `git rebase` | 77 | `cat >> docs/a.md <<'EOF' ..` then a push |

## The live shared hook

Read only, in a real checkout, with the shared hook that the global `core.hooksPath` names:

```
Command: the new hook, asked about three commands
Output:
gate: exit 0  <- cd <repo> && git push origin push-check-hook
gate: exit 2  <- git push --no-verify origin push-check-hook
gate: exit 2  <- cd <repo> && git push origin HEAD:master
```

## Affected suites

```
Command: bash bin/test-affected --base 3acfe6e7
Exit: 1
Output:
test-affected: 87 selected, 75 pass, 0 cached, 2 fail, 10 timeout, 1 uncovered
```

The host was at load 170 on 14 cores. The ten timeouts pass when run again with no 60 second limit. One failure was real: the new verb was not in `docs/reference/workflow-paths.md`; it is now, and `test-registry-verbs` passes 11 of 11. `test-gate-ledger-check-cache` failed a different check on each of three runs under load, and no file it reads is changed here; on the base commit it passed 48 of 48 at a lower load. CI has the final word.

The pre-PR check, once, at load 50 to 130:

```
Command: bash tests/run-all.sh --changed 3acfe6e7 --time
Exit: 1
Output:
run-all: FAILED -> test-front-door-advisory test-locale-temp-env-lint
run-all: 104 suites (51 run, 53 cached), 0 skipped for missing tooling
```

The lint failure was real, two `LC_ALL=C tr` prefixes in the new file, and is fixed. `test-front-door-advisory` missed a time limit in one case (B3b, 7 s) and passed in the run before that.

After the merge of `master` at 02b07e09 the branch is `master` plus this diff. The covering suites ran again on that tree:

```
Command: bash tests/test-ship-gate-push-guard.sh; bash tests/test-ship-gate-bypasses.sh; and test-registry-verbs, test-hard-rules-enforcers, test-locale-temp-env-lint, test-macos-small, test-ci-test-workflow, test-codex-hooks, test-ship-gate-refs-block
Exit: 0 (each)
Output:
passed 464, failed 0
passed 492, failed 0
```

## Accepted limits

- The gate checks that the line is in the hook. It does not check what the hook does.
- A hook disabled by an earlier call is found, because the hook is read for every push. A config file that names another hooks folder only on one branch (`includeIf "onbranch:.."`) is not followed.
- A call that starts inside `.git` has no work tree, and the gate skips it. That is older than this change.
- `open` cases of `push.txt` are as before: the parser has always let them through.

## Rollback

Revert the commits and run `bash lib/codex/repin.sh`. To switch the relaxed path off without a release, take the guard line out of the hook.
