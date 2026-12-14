# Verification: perf-remove-test-sleeps

Six race, orchestrate and capture suites ran in about 6 min of wall clock, mostly waiting. This change cuts the waits without removing a single assertion or negative control. The kit's own production defaults are unchanged.

## What changed

| Suite | Change |
|---|---|
| `test-wave-rolling` | 15 independent cases (own repo, run ledger and hang-file dir each) run 4 at a time; output printed in file order; fixed 0.5 s nap after the abort case became a poll. |
| `lib/proof-capture/tests/test-proof-capture` | Each case has a private tmp dir, pid record and output files and runs 4 at a time; waits poll at 0.02 to 0.05 s. |
| `test-goal-registry-race`, `test-attempt-state-race` | The 200 random-signal rounds and the three delay groups run in side-by-side lanes (same rounds, same checks, plus a guard that all 200 ran); watchdog tick 0.1 s to 0.02 s. |
| `test-goal-lock`, plus the two above | Live-holder bound cases use `GOAL_LOCK_TIMEOUT=1`; lower bound 800 ms, upper bound unchanged. |
| `test-flick` | New `FLICK_BOUND_SECS` shrinks the 10 s token-command limit, honoured only with `FLICK_TEST=1`. The production limit stays 10; a static check pins both. |

## Green run

```
Command: for i in 1 2 3; do the six suites, one after another; done (flake proof, sequential)
Exit: 0
Output:
  seq1 test-attempt-state-race.sh rc=0 41s
  seq1 test-wave-rolling.sh rc=0 35s
  seq1 test-proof-capture.sh rc=0 17s
  seq1 test-goal-registry-race.sh rc=0 18s
  seq1 test-flick.sh rc=0 51s
  seq1 test-goal-lock.sh rc=0 11s
  seq2 test-attempt-state-race.sh rc=0 41s
  seq2 test-wave-rolling.sh rc=0 30s
  seq2 test-proof-capture.sh rc=0 17s
  seq2 test-goal-registry-race.sh rc=0 25s
  seq2 test-flick.sh rc=0 59s
  seq2 test-goal-lock.sh rc=0 12s
  seq3 test-attempt-state-race.sh rc=0 41s
  seq3 test-wave-rolling.sh rc=0 32s
  seq3 test-proof-capture.sh rc=0 17s
  seq3 test-goal-registry-race.sh rc=0 19s
  seq3 test-flick.sh rc=0 50s
  seq3 test-goal-lock.sh rc=0 10s
Verdict: PASS
```

```
Command: RUN_ALL_JOBS=4 bash tests/run-all.sh --changed --time   (three passes in a row, host load 40 to 60)
Exit: 0
Output:
  run-all-jobs4 pass1 rc=0 83s
  run-all-jobs4 pass2 rc=0 87s
  run-all-jobs4 pass3 rc=0 87s
  run-all: all 33 suites passed, 0 skipped for missing tooling
Verdict: PASS
```

## Negative control

Each mutant lives in a scratch copy of the tree; the real tree was not touched. Every one turns the matching suite RED.

```
Command: bash tests/test-wave-rolling.sh   (orchestrate.sh with rolling admission forced off)
Exit: 1
Output:
  FAIL (a) no rolling-admission line
  FAIL (a) SG-03's prompt has no wave flip contract
  FAIL (a) SG-03 worktree missing
Verdict: RED as intended
```

```
Command: bash tests/test-goal-lock.sh   (goal_lock returns 0 without taking the lock)
Exit: 7
Output:
  FAIL mutual exclusion failed (bad=12 count=22 lock=present)
  FAIL live goal_lock holder bound failed (rc=0 elapsed=40ms err_lines=0 err=)
  FAIL raw perl flock contention failed (rc=0 elapsed=35ms out=ENTERED)
Verdict: RED as intended (the new 800 ms floor catches a lock that does not wait)
```

```
Command: bash tests/test-goal-lock.sh   (goal_lock ignores GOAL_LOCK_TIMEOUT, waits the 20 s default)
Exit: 5
Output:
  FAIL live goal_lock holder bound failed (rc=124 elapsed=10964ms err_lines=0 err=)
  FAIL raw perl flock contention failed (rc=124 elapsed=11112ms out=)
Verdict: RED as intended (the ceiling is unchanged and still catches an unbounded wait)
```

```
Command: bash tests/test-flick.sh   (the FLICK_BOUND_SECS hook removed from flick.sh)
Exit: 1
Output:
  FAIL: the production hard limit is still 10 s, and the shrink hook is gated on FLICK_TEST=1
  FAIL: the slow command was cut off at its 2 s limit (not 40) (took 10641 ms)
  FAIL: a TERM-ignoring command was escalated and flick returned inside the limit plus grace (took 11565 ms)
Verdict: RED as intended
```

```
Command: bash lib/proof-capture/tests/test-proof-capture.sh   (reap never sends KILL)
Exit: 1
Output:
  FAIL 5 deadline
  FAIL 6 TERM, INT and HUP to the tool
  FAIL 9 tape
  FAIL 13 a second signal during the reap
Verdict: RED as intended
```

## Not proven

- Wall-clock numbers come from one busy host (load average 40 to 120), so they carry noise. The before/after table in the PR pairs runs taken under comparable load.
- `test-attempt-state-race` section 7 (1,000 legal moves over 4 processes) and the per-assertion process spawns in `test-flick` are untouched: they are spawn-bound, not sleep-bound.
- The negative-control windows in `test-wave-rolling` (a session waits up to 3 s for an event that must NOT happen) stay as they are: shrinking them would weaken the control.
- Linux CI was not run locally; the lanes and polls use no platform-specific calls.
