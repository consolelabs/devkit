# Proof: suite-admission-lock

`tests/run-all.sh` waits its turn on a shared host. A run of two or more suites takes the host lock `$HOME/.local/state/mini-suite.lock`, then waits while macOS free swap is under 4 GB (checked once the swap file is 4 GB or larger). The load average never holds a run back. It gives up with exit 75 after `KIT_TEST_LOCK_WAIT` (1800 s). A one-suite run, `bin/test-affected`, `KIT_SUITE_LOCK=off` and CI take no lock. `tests/test-wrap.sh` runs its set under the same lock, as it did before.

## Lock and swap unit suite

Command: `bash tests/test-run-lock.sh`
Exit: 0
Output:
```text
=== many waiters on one dead lock ===
  8 waiters: 8 held the lock, at most 1 at the same time, 0 failed
  PASS all 8 waiters got the lock in turn
  PASS never more than 1 held it at the same time
  PASS the dead lock was reclaimed exactly once

=== the load average never holds a run back ===
  PASS load 99: the run starts at once (exit 0)
  PASS under the lock
  PASS and prints no wait line
test-run-lock: all 86 passed
```

## Admission suite (stub suites in a fixture kit)

Command: `bash tests/test-suite-admission.sh`
Exit: 0
Output:
```text
[7] two parallel runs SERIALIZE with the lock on, and the second says who it waits for
  ok: no overlap, 4 suite starts, the waiter named the holder
  ok: the lock is gone after both
[8] a loaded host (load 99) does not hold a run back
  ok: both suites ran at once, no wait line
[9] swap stays short: exit 75, no suite ran, the lock is released
  ok: exit 75, nothing ran, lock released, swap figures named
  ok: --list ignores short swap and takes no lock
test-suite-admission: all 16 passed
```

## Red on the previous head

The new unit suite against `tests/lib/run-lock.sh` and `lib/host/load-warn.sh` of 32604aea, with `KIT_LOAD_STUB=0` so the old load gate stays out of the other cases.

Command: `bash tests/test-run-lock.sh` (old lock code)
Exit: 1
Output:
```text
=== a lock with no holder info ===
  FAIL the wait line says it has no holder info
  FAIL an old lock with no info file is reclaimed (exit 0)
  FAIL an old lock with an empty info file is reclaimed (exit 0)
  PASS KIT_TEST_LOCK_WAIT=2s: the run still goes (exit 0)
  FAIL KIT_TEST_LOCK_WAIT=2s: one warning line
  PASS KIT_TEST_LOCK_POLL=2s: the run still goes (exit 0)
  FAIL KIT_TEST_LOCK_POLL=2s: one warning line
  PASS KIT_SUITE_GATE_POLL=2s: the run still goes (exit 0)
  FAIL KIT_SUITE_GATE_POLL=2s: one warning line
  8 waiters: 8 held the lock, at most 8 at the same time, 0 failed
  PASS all 8 waiters got the lock in turn
  FAIL never more than 1 held it at the same time
  FAIL the dead lock was reclaimed exactly once
  FAIL load 99: the run starts at once (exit 0)
  FAIL the wait line gives the swap figures
test-run-lock: 64 passed, 22 FAILED of 86
```

## Two real runs started together, host load stubbed at 99

Command: two copies of `RUN_ALL_NO_CACHE=1 KIT_LOAD_STUB=99 bash tests/run-all.sh --only run-all-time` at once, real lock path, each line stamped with the time.
Exit: 0
Output:
```text
--- run that got the lock
10:27:06 run-all: 3 suites, 4 at a time, 0 serial
10:27:22 run-all: all 3 suites passed, 0 skipped for missing tooling
--- run that waited
10:27:06 waiting for test lock held by pid 78858: <kit>/tests/run-all.sh --only run-all-time (since 2026-12-20 10:27:06)
10:27:23 run-all: 3 suites, 4 at a time, 0 serial
10:27:37 run-all: all 3 suites passed, 0 skipped for missing tooling
```

## `tests/test-test-affected.sh` on a loaded host

On 32604aea it took 1697 s, because `bin/test-affected` waited on the load gate. Now it takes no lock:

Command: `bash tests/test-test-affected.sh` (1-minute load 48)
Exit: 0
Output:
```text
test-test-affected: 75 passed, 0 failed
32 s wall
```

## Negative control: reclaim without the flock

```text
Command: bash tests/test-run-lock.sh
Exit: 0 (green before mutation)
Output:
  test-run-lock: all 86 passed
Mutation: in _rl_reclaim, drop the flock and the second look (why=unchecked)
Changed: tests/lib/run-lock.sh
Exit: 1 (under mutation, RED expected)
Output:
  test-run-lock: 83 passed, 3 FAILED of 86
Restore: git checkout HEAD -- tests/lib/run-lock.sh
Exit: 0 (green after restore)
Verdict: PASS
```

## Rollback

Revert the commits. The lock is a directory under `$HOME/.local/state`. A lock left by a killed run is reclaimed by the next run.
