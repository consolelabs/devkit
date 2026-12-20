# Verification: test-temp-leaks

Test runs left temp dirs in the per-user temp dir for good (31,000 dirs, 34 GB on the Mini, fseventsd busy indexing them). Each suite now runs under its own `TMPDIR` that the runner removes, and the scripts that leaked are fixed at the source.

## Green run

```text
Command: leak count of the named leakers in the host temp dir, fixed runner and code, 7 suites that leaked before
         (test-mega-tick test-orchestrate-orca test-goal-lock test-wave-rolling test-spec-next-spent test-goal-registry-race test-attempt-state-race)
Exit: 0
Output: FIXED runner+code: leak-named entries in host temp dir before=6223 after=6223 new=0

Command: one fixed-runner pass over the 199 suites the diff touches (RUN_ALL_JOBS=2): exit 1, 8 red; then each of the 8 re-run alone after the fixes
Exit: 0
Output: test-host-load-warn ok (it was red on host load 50), test-mktemp-template-guard ok, test-proof-capture-route ok, test-run-all-cache-schedule ok,
        test-suppression-creep ok, test-test-affected-cache ok, test-test-affected-parallel ok, test-test-affected ok

Command: 73 suites edited at that point (12 since reverted), each with a private TMPDIR, leftover counted after (bash /tmp/lc1.sh <repo> <suite>)
Exit: 0
Output: 73 of 73 rc=0; 0 leftover, except uv's own lock file in 1 suite
```

## Negative control

The old runner and old code, same 7 suites, same count.

```text
Command: the same 7 suites through the master runner (tests/run-all.sh --only <suite>, one at a time)
Exit: 0
Verdict: RED
Output: OLD runner+code  : leak-named entries in host temp dir before=5970 after=6223 new=253
```

Per suite, old code, private TMPDIR, what stayed behind: `test-orchestrate-orca` 171 (`orca-lock-start.*`), `test-wave-rolling` 48 (`flip-own-pid.*`), `test-mega-tick` 35 (`mega-tick-pid.*`), `test-hooks` 30, `test-proof-capture-route` 6, one each for `test-goal-lock`, `test-goal-registry-race`, `test-attempt-state-race`, `test-spec-next-spent`. All 0 after.

## Leaks fixed at the source

| Where | Leak |
|---|---|
| `tests/run-all.sh`, `bin/test-affected`, `tests/lib/suite-tmp.sh` | one private `TMPDIR` per suite, removed after it; a bare macOS `mktemp` is steered into it; `RUN_ALL_LEAK_LOG` names leakers |
| `scripts/pr-shape.sh` | shellcheck work dir had no trap (923 dirs) |
| `bin/release` | stage dir had no trap (kept only on `--dry-run`) |
| `lib/config/hook-module.sh` | not in this PR: a hard path that owes the full lane; the stamp file leaks when `modules.tsv` is missing (follow-up) |
| `lib/queue/orchestrate.sh`, `lib/queue/orca-backend.sh`, `lib/mega/mega.sh` | the lock pid file was moved to `TMPDIR` on every unlock (3000 `flip-own-pid`, 1300 `orca-lock-start`, 300 `mega-tick-pid`) |
| `lib/adapters/hermes/legs/mirror.sh` | the discard dir (283 `board-mirror-discard` on the Mini) is removed when the leg exits |
| `lib/wrap/wrap-apply.sh` | PR snapshot file minted in a subshell never reached the parent's cleanup |
| four tests | the cleanup guard `[ "$(sh -c 'echo $PPID')" = "$MAIN_PID" ]` never matched, so cleanup never ran |
| 73 tests | one scratch root, removed on exit (the suites with old shellcheck warnings are left as they were; the runner contains them) |

## Second pass, 18 suites checked alone under a private TMPDIR

```text
Command: bash /tmp/lc1.sh <repo> <suite>, 2 at a time, over test-board-states test-mega-merge test-model-routing test-no-personal-paths test-queue-board-flip test-queue test-quiz-gate test-release test-reserved-config-guard test-turn-cap test-weekend-batch test-wrap-carry test-wrap-commit-hygiene test-wrap-merge test-wrap-session test-wrap-sweep test-wrap-worker-hygiene test-spec-reserve
Exit: 0
Output: 18 of 18 rc=0 leftover=0 (before the edits the same suites left 1 to 31 each)
```

macOS CI found a second path bug: with a symlinked or slash-ended TMPDIR `test-ui-acceptance-verifier` and the proof-capture suite compare a printed path with a resolved one. Negative control: with the committed helper `test-ui-acceptance-verifier` is red under `run-all.sh`; with the `pwd -P` line it is green.

## Not done

- A full 433-suite run was not completed: the Mini load reached 1000 and the coordinator stopped the run. The diff-scoped pass (199 suites) and the old-vs-fixed control above stand in for it.
- The per-board and per-staging `*.lock` files in the temp dir are one per distinct board path by design (a stable flock address); in tests they now land in the private `TMPDIR`.
- `lib/mega/mega.sh` still moves a stale pid file of a dead holder aside (test C40 asserts it); that is rare and one file per reclaim.

## Rollback

Revert the PR. Nothing else changes: no config, no data, no schema. Without `tests/lib/suite-tmp.sh` the runners fall back to the host `TMPDIR`, as before, and the temp dirs the old code left in the per-user temp dir can be cleared by hand.
