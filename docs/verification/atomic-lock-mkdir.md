# Proof: a lock directory has one owner

Headless shell change, no visible surface.

`mkdir` from uutils exits 0 for every process that races on one path. Every lock that took exit 0 as ownership now creates its directory with perl's `mkdir`, which is one mkdir(2) call.

## New test on the branch

```
Command: bash tests/test-lock-atomic-create.sh
Exit: 0
Output:
  PASS run-lock: the first owner gets the free lock
  PASS run-lock: a second owner is refused while the first is alive
  PASS run-lock: refused when a rival takes the lock during the stale takeover
  PASS run-lock: that takeover did run
  PASS host-slots: the first owner gets the free lock
  PASS host-slots: a second owner is refused while the first is alive
  PASS host-slots: refused when a rival takes the lock during the stale takeover
  PASS host-slots: that takeover did run
  PASS mega: the first owner gets the free lock
  PASS mega: a second owner is refused while the first is alive
  PASS mega: refused when a rival takes the lock during the stale takeover
  PASS mega: that takeover did run
  PASS orchestrate: the first owner gets the free lock
  PASS orchestrate: a second owner is refused while the first is alive
  PASS orchestrate: refused when a rival takes the lock during the stale takeover
  PASS orchestrate: that takeover did run
  PASS orca: the first owner gets the free lock
  PASS orca: a second owner is refused while the first is alive
  PASS orca: refused when a rival takes the lock during the stale takeover
  PASS orca: that takeover did run
  PASS skill-curator: the first owner gets the free lock
  PASS skill-curator: a second owner is refused while the first is alive
  PASS skill-curator: refused when a rival takes the lock during the stale takeover
  PASS skill-curator: that takeover did run
  PASS wrap: the first owner gets the free lock
  PASS wrap: a second owner is refused while the first is alive
  PASS wrap: refused when a rival takes the lock during the stale takeover
  PASS wrap: that takeover did run
=== the create itself, in both copies ===
  PASS atomic_mkdir (perl): makes it once, then refuses
  PASS atomic_mkdir (perl): permissions follow the umask
  PASS atomic_mkdir (no perl): makes it once, then refuses
  PASS atomic_mkdir (no perl): permissions follow the umask
  PASS _rl_mkdir (perl): makes it once, then refuses
  PASS _rl_mkdir (perl): permissions follow the umask
  PASS _rl_mkdir (no perl): makes it once, then refuses
  PASS _rl_mkdir (no perl): permissions follow the umask

lock-atomic-create: 36 passed, 0 failed
Verdict: PASS
```

## Negative control: the same test on master (6e877e2b)

The fake `mkdir` exits 0 when the directory exists. The FAIL lines for the helper functions are left out here, because master has no such functions. `host-slots` is green on master: its owner is decided by an exclusive create of the `pid` file.

```
Command: bash tests/test-lock-atomic-create.sh
Exit: 1
Output:
  FAIL run-lock: a second owner is refused while the first is alive (want 'refused', got 'owned')
  FAIL run-lock: refused when a rival takes the lock during the stale takeover (want 'refused', got 'owned')
  FAIL run-lock: that takeover did run (want 'yes', got 'no')
  FAIL mega: a second owner is refused while the first is alive (want 'refused', got 'owned')
  FAIL mega: refused when a rival takes the lock during the stale takeover (want 'refused', got 'owned')
  FAIL mega: that takeover did run (want 'yes', got 'no')
  FAIL orchestrate: a second owner is refused while the first is alive (want 'refused', got 'owned')
  FAIL orchestrate: refused when a rival takes the lock during the stale takeover (want 'refused', got 'owned')
  FAIL orchestrate: that takeover did run (want 'yes', got 'no')
  FAIL orca: a second owner is refused while the first is alive (want 'refused', got 'owned')
  FAIL orca: refused when a rival takes the lock during the stale takeover (want 'refused', got 'owned')
  FAIL orca: that takeover did run (want 'yes', got 'no')
  FAIL skill-curator: a second owner is refused while the first is alive (want 'refused', got 'owned')
  FAIL skill-curator: refused when a rival takes the lock during the stale takeover (want 'refused', got 'owned')
  FAIL skill-curator: that takeover did run (want 'yes', got 'no')
  FAIL wrap: a second owner is refused while the first is alive (want 'refused', got 'owned')
  FAIL wrap: refused when a rival takes the lock during the stale takeover (want 'refused', got 'owned')
  FAIL wrap: that takeover did run (want 'yes', got 'no')
lock-atomic-create: 10 passed, 26 failed
Verdict: RED, as expected
```

On master the takeover case never reaches the second create, because the first one already lies. So the second creates were put back to plain `mkdir` alone, in a copy of the branch:

```
Command: bash tests/test-lock-atomic-create.sh
Exit: 1
Output:
  FAIL orca: a second owner is refused while the first is alive (want 'refused', got 'owned')
  FAIL orca: refused when a rival takes the lock during the stale takeover (want 'refused', got 'owned')
  FAIL skill-curator: refused when a rival takes the lock during the stale takeover (want 'refused', got 'owned')
  FAIL wrap: refused when a rival takes the lock during the stale takeover (want 'refused', got 'owned')
lock-atomic-create: 32 passed, 4 failed
Verdict: RED, as expected
```

## The suite that failed in CI, 5 runs at the same time

```
Command: bash tests/test-run-lock.sh
Exit: 0
Output:
test-run-lock: all 128 passed
test-run-lock: all 128 passed
test-run-lock: all 128 passed
test-run-lock: all 128 passed
test-run-lock: all 128 passed
Verdict: PASS
```

## The impl-notes check (case 10b)

`sed` into `grep -q` under pipefail, GNU sed 4.9 on Linux with 4 cores. `sed_failed` counts rounds where grep matched and sed died on the closed pipe.

```
Command: the old line, 1500 rounds idle, then 1500 rounds with 8 busy loops
Exit: 0
Output:
idle: rounds=1500 sed_failed=2 grep_failed=0
load8: rounds=1500 sed_failed=35 grep_failed=0
Verdict: RED, the old line fails at random
```

```
Command: the new line (capture, then here-string), 1500 rounds with 8 busy loops
Exit: 0
Output:
new form load8: rounds=1500 failed=0
Verdict: PASS
```

The CI log does not name the failed case, so this shows a cause that fits, not the exact line of that run.

## NOT ok lines in run-all

```
Command: bash tests/test-run-all-timeout.sh
Exit: 0
Output:
  ok: both failing lines are shown, the passing one is not
test-run-all-timeout: all 17 passed
Verdict: PASS
```

The same test file on master:

```
Command: bash tests/test-run-all-timeout.sh
Exit: 1
Output:
  FAIL: rc=1 out=run-all: 1 suites, 4 at a time, 0 serial
test-run-all-timeout: 16 passed, 1 FAILED
Verdict: RED, as expected
```

## Affected suites

```
Command: bash tests/run-all.sh --changed --time
Exit: 1
Output:
test-host-slots                                ok (14s)
test-mega-box                                  FAIL (rc=1) (3s)
test-mega-gate-head                            ok (11s)
test-mega-gate-parity                          ok (13s)
test-mega-labels                               ok (0s)
test-mega-merge                                ok (4s)
test-mega-reconcile                            ok (3s)
test-mega-report                               ok (0s)
test-mega-review                               ok (1s)
test-mega-tick                                 ok (15s)
test-mega                                      ok (0s)
test-orchestrate-gate-dispatch                 ok (16s)
test-orchestrate-hardening                     ok (2s)
test-orchestrate-orca                          ok (99s)
test-orchestrate-redact-inode                  ok (1s)
test-orchestrate-serial-join                   ok (30s)
test-orchestrate-tiered                        ok (10s)
test-orchestrate                               ok (50s)
test-run-all-timeout                           ok (12s)
test-run-lock                                  ok (37s)
test-ship-gate-impl-notes                      ok (22s)
test-wrap-apply-ignored                        ok (19s)
test-wrap-apply                                FAIL (rc=1) (71s)
test-wrap-busy-no-switch                       ok (5s)
test-wrap-carry                                ok (19s)
test-wrap-ci                                   FAIL (rc=1) (38s)
test-wrap-cli                                  ok (3s)
test-wrap-commit-hygiene                       FAIL (rc=1) (4s)
test-wrap-deploy                               ok (4s)
test-wrap-detached-sweep                       ok (4s)
test-wrap-flick                                ok (1s)
test-wrap-fresh-guard                          ok (39s)
test-wrap-ladder                               FAIL (rc=1) (5s)
test-wrap-land-gate                            FAIL (rc=1) (2s)
test-wrap-land-remerge-checks                  ok (3s)
test-wrap-land                                 FAIL (rc=1) (95s)
test-wrap-log                                  FAIL (rc=1) (9s)
test-wrap-merge-gate                           ok (7s)
test-wrap-merge-nopull                         ok (8s)
test-wrap-merge-resync                         ok (18s)
test-wrap-merge-stacked                        ok (7s)
test-wrap-merge                                ok (31s)
test-wrap-pull                                 ok (11s)
test-wrap-rebase                               ok (9s)
test-wrap-report-lint                          ok (8s)
test-wrap-scan                                 ok (3s)
test-wrap-session                              ok (26s)
test-wrap-ship                                 ok (11s)
test-wrap-start                                ok (5s)
test-wrap-sweep-lock                           ok (12s)
test-wrap-sweep                                ok (20s)
test-wrap-worker-hygiene                       ok (15s)
run-all: 124 suites run, 1 skipped for missing tooling
Verdict: INCONCLUSIVE in this container, CI decides
```

14 suites were red. `test-operator-pin` was a real gap in the new test. It is fixed and now passes 4 of 4. The other 13, run alone on untouched master in the same container, are red there too, with the same failing checks:
`mega-box`, `run-all-cache-schedule`, `subagent-panes` (timeout), `suite-admission`, `suites-collect`, `wave-detach-tty`, `wrap-apply`, `wrap-ci`, `wrap-commit-hygiene`, `wrap-ladder`, `wrap-land-gate`, `wrap-land`, `wrap-log`.
Their cause here was not traced.

The affected run does not select the skill-curator suites, so they were run directly:

```
Command: bash lib/skill-curator/tests/<each>.sh
Exit: 0
Output:
test-async.sh exit=0 test-async: all 2 passed
test-curate.sh exit=0 test-curate: all 11 passed
test-hook-async.sh exit=0 test-hook-async: all 4 passed
test-install.sh exit=0 test-install: all 6 passed
test-promote-digest.sh exit=0 test-promote-digest: all 17 passed
test-promote.sh exit=0 test-promote: all 11 passed
test-reentrancy.sh exit=0 test-reentrancy: all 3 passed
test-reviewer.sh exit=0 test-reviewer: all 17 passed
test-signal-gate.sh exit=0 test-signal-gate: all 13 passed
test-staging-gate.sh exit=0 test-staging-gate: all 5 passed
test-surface.sh exit=0 test-surface: all 4 passed
test-transcript-parse.sh exit=0 test-transcript-parse: all 6 passed
Verdict: PASS
```

## Shellcheck

```
Command: shellcheck -S warning <the 11 touched scripts>
Exit: 1
Output:
lib/mega/mega.sh line 548: SC2209 (warning)
tests/run-all.sh line 608: SC2337 (warning)
Verdict: PASS, both lines are unchanged from master and no new warning
```

Bash 3.2 was not run here. CI has that check on macOS.
