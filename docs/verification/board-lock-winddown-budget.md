# Verification: board-lock-winddown-budget

Test-only fix to `tests/test-board-lock-required.sh` (section 10 signal teardown blocks). No product code in `lib/board/backlog.sh` or `lib/sync/sync_core.py` changed. Headless test suite, no visible surface.

## Cause

Nightly regression alert `#3680` (`consolelabs/devkit` `master` at `34e56ec`, run by `launchd` with `nice 10`, 2 jobs) failed 2 of 117 assertions in `test-board-lock-required` under Homebrew bash:

- `FAIL verb exits non-zero on SIGINT during slow child wind-down (rc=1 err=... subprocess.TimeoutExpired: ... 'backlog.sh', 'set', 'WK-001', 'claimed' timed out after 10 seconds)`
- `FAIL temp file beside board removed on SIGINT during slow child wind-down (stray=1)`

The product code is correct. The test is not. After the SIGINT the verb has to unwind a chain of four processes (awk shim, inner `backlog.sh`, the Python lock wrapper, the outer `backlog.sh`), and every hop forks and execs (`sleep 0.4` in the shim trap, `rm -f` in the verb trap). The harness gave that whole chain a fixed 10 s wall-clock budget (`p.wait(timeout=10)`), a 5 s budget for the ready file, and a 10 s budget for the inner pid to exit. A host that is busy enough to leave a forked child waiting for CPU for 10 s blows the budget. The `finally:` block then SIGKILLs the process group, which stops the verb mid-cleanup, so the temp file stays: `stray=1` is a consequence of the timeout, not a second bug.

Evidence that the chain was only slow and not stuck: on a starved host the process tree captured at the 10 s mark was still advancing (a forked `bash` not yet exec'd into `sleep 0.4`, a forked `bash` not yet exec'd into `rm`, and in one capture `sleep 0.4` itself still running 38 s after the signal). On an idle host the same wait takes about 0.5 s. The shim's own ceiling (200 ticks of 0.05 s, about 10 s) sat on the same budget, so a late-noticing harness could also see the verb run to normal completion.

## Fix

In `tests/test-board-lock-required.sh`:

- Hang ceilings in the TERM/INT/HUP block, the slow wind-down block and the mktemp block move from 10 s (ready poll 5 s) to 60 s. They exist to catch a stuck verb, not to time the teardown. A verb that really ignores SIGINT still fails: it runs to the end, exits 0 and trips `expected non-zero exit`, or it trips the 60 s ceiling.
- The awk shim reads its tick ceiling from `PAUSE_MAX_TICKS` (default 200, unchanged). The two blocks above set it to 1200 so the shim cannot expire before the harness has signalled. The SIGINT-ignoring block keeps the default because it relies on the shim expiring on its own.
- The slow wind-down block reads its shim delay from `BOARD_LOCK_WINDDOWN_SECS` (default `0.4`, unchanged). This makes the failure deterministic without a loaded host.
- No assertion changed. The 3 s promptness check in the second-SIGINT block is left as is: it is the assertion itself.

## Negative control

Scratch copy of `34e56ec` (`git archive 34e56ec`) with the only change `PAUSE_INT_DELAY="0.4"` to `"12"` (a wind-down longer than the 10 s ceiling, standing in for a starved host). It reproduces the exact nightly failure:

```text
Command: bash tests/test-board-lock-required.sh   # in the 34e56ec scratch copy, wind-down 12s
Exit: 1
Output:
  FAIL verb exits non-zero on SIGINT during slow child wind-down (rc=1 err=Traceback (most recent call last):   File "<stdin>", line 18, in <module> ... subprocess.TimeoutExpired: Command '[... 'backlog.sh', 'set', 'WK-001', 'claimed']' timed out after 10 seconds)
  PASS board unchanged after SIGINT during slow child wind-down
  FAIL temp file beside board removed on SIGINT during slow child wind-down (stray=1)

test-board-lock-required: 115/117 passed, 2 failed
```

Verdict: RED, as expected. Same two FAIL lines, same count (115/117) as the nightly.

## Green run (same 12 s wind-down, after the fix)

```text
Command: BOARD_LOCK_WINDDOWN_SECS=12 /opt/homebrew/bin/bash tests/test-board-lock-required.sh
Exit: 0
Output:
  PASS verb exits non-zero on SIGINT during slow child wind-down
  PASS board unchanged after SIGINT during slow child wind-down
  PASS temp file beside board removed on SIGINT during slow child wind-down
test-board-lock-required: 117/117 passed, 0 failed
```

```text
Command: BOARD_LOCK_WINDDOWN_SECS=12 /bin/bash tests/test-board-lock-required.sh
Exit: 0
Output:
  PASS verb exits non-zero on SIGINT during slow child wind-down
  PASS board unchanged after SIGINT during slow child wind-down
  PASS temp file beside board removed on SIGINT during slow child wind-down
test-board-lock-required: 117/117 passed, 0 failed
```

Verdict: PASS

## Consecutive runs, default settings (15/15 on each bash)

```text
Command: for b in /opt/homebrew/bin/bash /bin/bash; do for i in $(seq 1 15); do $b tests/test-board-lock-required.sh | tail -1; done; done
Exit: 0
Output:
/opt/homebrew/bin/bash 15/15 consecutive passes (each: test-board-lock-required: 117/117 passed, 0 failed)
/bin/bash 15/15 consecutive passes (each: test-board-lock-required: 117/117 passed, 0 failed)
```

Verdict: PASS

## Guards and lint

```text
Command: bash tests/test-mktemp-template-guard.sh; bash tests/test-pipefail-sigpipe-lint.sh; bash tests/test-locale-temp-env-lint.sh; bash scripts/check-features-sync.sh; shellcheck -S warning tests/test-board-lock-required.sh
Exit: 0
Output:
=== 11 passed, 0 failed ===
test-pipefail-sigpipe-lint.sh: 6 passed, 0 failed
test-locale-temp-env-lint.sh: 5 passed, 0 failed
feature-registry: docs/reference/FEATURES.md is fresh
shellcheck clean
```

Verdict: PASS
