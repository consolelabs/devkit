# Proof: suite-admission-lock

`tests/run-all.sh` and `bin/test-affected` wait their turn on a shared host. A run that starts two or more suites takes the host lock `$HOME/.local/state/mini-suite.lock`, then waits while the 1-minute load is 30 or more or macOS free swap is under 4 GB. It gives up with exit 75 after `KIT_TEST_LOCK_WAIT` (1800 s). A one-suite run, `KIT_SUITE_LOCK=off` and CI skip it.

Finding: the old code already had a per-uid lock in `/tmp` (default settings serialize, see the control below). It overlapped only through the `KIT_TEST_LOCK=0` bypass, another uid, or the run-anyway after 30 minutes, and it had no load or swap gate.

## Recorded run: admission suite (tiny stub suites in a fixture kit)

Command: `bash tests/test-suite-admission.sh`
Exit: 0
Output:
```text
[1] the lock is held while a multi-suite run works, then released
  ok: both suites saw the lock; it is gone after the run
[2] a failing suite still releases the lock, and the exit code is the suites' verdict
  ok: exit 1 and the lock is released
[3] a one-suite run takes no lock
  ok: --only a single suite: lock absent while it ran
  ok: a one-suite run goes ahead while another run holds the lock
[4] SIGINT and SIGTERM to the run (whole process group, as Ctrl-C does) release the lock
  ok: SIGINT: run ended (rc=130), lock released
  ok: SIGTERM: run ended (rc=143), lock released
[5] a stale lock (dead pid) is reclaimed and the run goes ahead
  ok: reclaimed with one log line, ran, released
[6] NEGATIVE CONTROL: two parallel runs OVERLAP with the lock off (one suite at a time per run, so any overlap is between the runs)
  ok: lock off: suites of the two runs ran at the same time (start alpha,start alpha,end alpha,end alpha,start beta,start beta,end beta,end beta,)
[7] two parallel runs SERIALIZE with the lock on, and the second says who it waits for
  ok: no overlap, 4 suite starts, the waiter named the holder
  ok: the lock is gone after both
[8] a busy host (load 45) holds the run back until the load falls
  ok: no suite started at load 45; both ran once it fell to 5
[9] load that never falls: exit 75, no suite ran, the lock is released
  ok: exit 75, nothing ran, lock released
  ok: --list ignores the busy host and takes no lock
[10] opt-outs: KIT_SUITE_LOCK=off and CI skip the lock and the gate
  ok: KIT_SUITE_LOCK=off ran at load 45 beside a held lock
  ok: CI=true ran at load 45 beside a held default lock
  ok: without CI the same default lock holds the run back (exit 75)
[11] bin/test-affected takes the same lock for a multi-suite run
  ok: two suites: both saw the lock, released after
  ok: held lock: waits, gives up with 75, runs nothing
  ok: one suite: no lock taken, ran beside a held lock

test-suite-admission: all 19 passed
rc=0
```

## Recorded run: unit suite for the lock and gate

Command: `bash tests/test-run-lock.sh`
Exit: 0
Output (section headers and totals; every case passes, 77 in all):
```text
=== acquire and release ===
=== a second run waits for the first ===
=== stale holder ===
=== skips ===
=== give up with exit 75, not run anyway ===
=== a plain mkdir/rmdir holder (no info file) ===
=== the busy-host gate ===
=== the swap gate (macOS vm.swapusage) ===
=== the locked child gets default INT and QUIT ===
test-run-lock: all 77 passed
rc=0
```

## Negative control: the same two parallel runs on the old code

Command: the PR 1352 head `tests/run-all.sh` and `tests/lib/run-lock.sh` copied into a fixture kit with two 2-second stub suites, two runs 0.5 s apart.
Exit: 0
Output:
```text
OLD run-all (1352 head), two parallel runs, default settings:
start alpha end alpha start beta end beta start alpha end alpha start beta end beta 
OLD run-all, two parallel runs, KIT_TEST_LOCK=0:
start alpha start alpha end alpha start beta end alpha start beta end beta end beta 
OLD run-all, load stubbed at 99, KIT_TEST_LOCK=0, one run:
start alpha end alpha start beta end beta (started at once: no load gate)
```

Reading: with the lock on (old default or new), the four stub starts never overlap. With the bypass (old `KIT_TEST_LOCK=0`, new `KIT_SUITE_LOCK=off`, case 6 above) the two runs start suites together. The new suite also mutation-checked the plain mkdir/rmdir holder case: a build whose waiter writes an info file into a lock it does not hold fails 6 checks in `tests/test-run-lock.sh`.

## Rollback

Revert the commit. The lock is a directory under `$HOME/.local/state`; if a run is killed with SIGKILL its lock is reclaimed by the next run (dead pid). A stuck one is cleared with `rmdir ~/.local/state/mini-suite.lock` when it holds no info file, else by deleting that directory.
