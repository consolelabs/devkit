# Proof: suite-admission-lock

Big test runs (more than 20 suites) take turns on a shared host. Such a `tests/run-all.sh` run takes the host lock `$HOME/.local/state/mini-suite.lock`, then waits while macOS swap in use is 16 GB or more. The load average never holds a run back. It gives up with exit 75 after `KIT_TEST_LOCK_WAIT` (1800 s). A run of 20 suites or fewer (`KIT_SUITE_LOCK_MIN`, default 21), `bin/test-affected`, `KIT_SUITE_LOCK=off` and CI take no lock. `tests/test-wrap.sh` runs its set under the same lock, as it did before.

Swap in use is the signal because free swap stays small on a healthy Mac: swap files are added on demand, and 30 readings from one Mac over several days never passed 1.7 GB free.

## Unit suite

Command: `bash tests/test-run-lock.sh`
Exit: 0
Output:
```text
  PASS a folder with only a text file named info: nothing changed
  PASS a folder with only an empty info file: nothing changed
  PASS a dead-pid info beside another file: nothing changed
  PASS a symlink to a folder: nothing changed
  PASS an info that is a symlink: nothing changed
  PASS a plain file: nothing changed
  PASS INT to the group during the swap wait: it was waiting
  PASS INT to the group: the run ended (rc=130) and the lock is gone
  PASS TERM to the group during the swap wait: it was waiting
  PASS TERM to the group: the run ended (rc=143) and the lock is gone
  PASS HUP to the group during the swap wait: it was waiting
  PASS HUP to the group: the run ended (rc=129) and the lock is gone
  PASS TERM to the pid during the swap wait: it was waiting
  PASS TERM to the pid: the run ended (rc=143) and the lock is gone
  PASS INT between mkdir and the info write: the run ends and leaves no lock (rc=130)
  PASS TERM between mkdir and the info write: the run ends and leaves no lock (rc=143)
  PASS HUP between mkdir and the info write: the run ends and leaves no lock (rc=129)
  8 waiters: 8 held the lock, at most 1 at the same time, 0 failed
  PASS all 8 waiters got the lock in turn
  PASS never more than 1 held it at the same time
  PASS the dead lock was reclaimed exactly once
  PASS total 3 GB, used 1.7: runs at once
  PASS total 10 GB, used 8.7: runs at once
  PASS total 28 GB, used 27: waits, then exit 75
  PASS used swap drops below 16 while waiting: the run starts (exit 0)
test-run-lock: all 127 passed
```

## Admission suite (stub suites in a fixture kit)

Command: `bash tests/test-suite-admission.sh`
Exit: 0
Output:
```text
  ok: SIGINT: run ended (rc=130), lock released
  ok: SIGTERM: run ended (rc=143), lock released
  ok: SIGHUP: run ended (rc=129), lock released
  ok: SIGINT during the swap wait: run ended (rc=130), lock released
  ok: SIGTERM during the swap wait: run ended (rc=143), lock released
  ok: SIGHUP during the swap wait: run ended (rc=129), lock released
[7] two parallel runs SERIALIZE with the lock on, and the second says who it waits for
  ok: no overlap, 4 suite starts, the waiter named the holder
[8] a loaded host (load 99) does not hold a run back
[9] swap stays high: exit 75, no suite ran, the lock is released
  ok: exit 75, nothing ran, lock released, used swap and limit named
[11] only big runs take turns: 20 suites start beside a live holder, 21 wait (default minimum)
  ok: 20 suites start at once beside a live holder
  ok: 20 suites do not check swap
  ok: a bad minimum warns once and uses 21
  ok: 21 suites wait, say why, and give up with 75
test-suite-admission: all 24 passed
```

## Red on the previous head

The suites as of c8761db5 against the code of a17d7287.

Command: `bash tests/test-run-lock.sh` (a17d7287 code, chosen lines)
Exit: 1
Output:
```text
  FAIL a folder with only a text file named info: nothing changed
  FAIL a symlink to a folder: nothing changed
  FAIL 'relative/lock': the default lock is used, so its holder blocks (exit 75)
  FAIL 'relative/lock': one warning line
  FAIL '-lock': the default lock is used, so its holder blocks (exit 75)
  FAIL '-lock': one warning line
  FAIL trailing slashes: a dead lock is still reclaimed (exit 0)
  FAIL INT to the group: the run ended (rc=130) and the lock is gone
  FAIL TERM to the group: the run ended (rc=143) and the lock is gone
  FAIL HUP to the group: the run ended (rc=129) and the lock is gone
  FAIL TERM to the pid: the run ended (rc=143) and the lock is gone
  FAIL TERM between mkdir and the info write: the run ends and leaves no lock (rc=143)
  FAIL total 10 GB, used 8.7: runs at once
  FAIL the wait line shows used swap and the limit
test-run-lock: 88 passed, 39 FAILED of 127
```

Command: `bash tests/test-suite-admission.sh` (a17d7287 code)
Exit: 1
Output:
```text
  FAIL: SIGINT swap wait rc=130 lock=present
  FAIL: SIGTERM swap wait rc=143 lock=present
  FAIL: SIGHUP swap wait rc=129 lock=present
test-suite-admission: 16 passed, 4 FAILED
```

## Red for the 20-suite case

Command: `bash tests/test-suite-admission.sh` (759a5c6e code)
Exit: 1
Output:
```text
  FAIL: 20: rc=75 starts=0 out=waiting for test lock held by pid 58435: other run
  FAIL: 20 high swap: rc=75
  FAIL: bad minimum: rc=75 out=waiting for test lock held by pid 58435: other run
  FAIL: 21: rc=75 starts=0 out=waiting for test lock held by pid 58435: other run
test-suite-admission: 20 passed, 4 FAILED
```

## Two real runs started together

Command: two copies of `RUN_ALL_NO_CACHE=1 bash tests/run-all.sh --only run-all-time` at once, a private lock path, the real swap reading (1.7 GB in use), each line stamped with the time. First with `KIT_SUITE_LOCK_MIN=2` so these 3 suites count as big, then at the default.
Exit: 0
Output:
```text
--- KIT_SUITE_LOCK_MIN=2: run that got the lock
11:20:34 run-all: 3 suites, 4 at a time, 0 serial
11:20:53 run-all: all 3 suites passed, 0 skipped for missing tooling
--- KIT_SUITE_LOCK_MIN=2: run that waited
11:20:34 waiting for test lock held by pid 50002: <kit>/tests/run-all.sh --only run-all-time (since 2026-12-20 11:20:34); big test runs (more than 1 suites) take turns
11:20:54 run-all: 3 suites, 4 at a time, 0 serial
11:21:09 run-all: all 3 suites passed, 0 skipped for missing tooling
--- default: run 1
11:21:10 run-all: 3 suites, 4 at a time, 0 serial
11:21:26 run-all: all 3 suites passed, 0 skipped for missing tooling
--- default: run 2
11:21:10 run-all: 3 suites, 4 at a time, 0 serial
11:21:26 run-all: all 3 suites passed, 0 skipped for missing tooling
```

## Negative control: reclaim without the flock

```text
Command: bash tests/test-run-lock.sh
Exit: 0 (green before mutation)
Output:
  test-run-lock: all 127 passed
Mutation: in _rl_reclaim, drop the flock and the second look (why=unchecked)
Changed: tests/lib/run-lock.sh
Exit: 1 (under mutation, RED expected)
Output:
  test-run-lock: 125 passed, 2 FAILED of 127
Restore: git checkout HEAD -- tests/lib/run-lock.sh
Exit: 0 (green after restore)
Verdict: PASS
```

## Repeated runs of both suites

Each suite ran 10 times with SIGHUP ignored on entry and 10 times normally, two suites at a time.

Command: `perl -e '$SIG{HUP}=shift; exec @ARGV' <IGNORE|DEFAULT> bash tests/test-<suite>.sh`, in a loop
Exit: 0
Output:
```text
commit    suite            SIGHUP ignored   normal
aef6160b  suite-admission  10 of 10 failed  0 of 10 failed
aef6160b  run-lock          1 of 10 failed  0 of 10 failed
57373147  suite-admission   0 of 10 failed  0 of 10 failed
57373147  run-lock          0 of 10 failed  0 of 10 failed
```

One limit comes from bash itself: an INT that lands while bash forks a child can be dropped. A script with one loop of `echo` and `sleep`, no lock code, signalled on its line, dropped 1 of 60; signalled once the `sleep` existed, 0 of 60. A second Ctrl-C ends such a run, and the lock is released on exit. The signal cases therefore wait for the `sleep` child.

## Rollback

Revert the commits. The lock is a directory under `$HOME/.local/state`. A lock left by a killed run is reclaimed by the next run.
