# Verification: test fixture dirs leaked into TMPDIR

On a host that runs the suites all day, `$TMPDIR` held about 54,000 `kit.*` entries (about 26 GB) after 2.4 days of uptime, growing near 9 GB a day. The largest class, 640 dirs holding only `kit.toml` and `lib/` (about 21 MB each, 13.7 GB), came from `tests/test-ceremony-fits-diff.sh`, 32 per run.

## Cause

24 suites share the helper `_mk() { d="$(mktemp -d ...)"; TMPS+=("$d"); printf '%s' "$d"; }`. Every caller writes `d="$(_mk)"`. The command substitution is a subshell, so `TMPS+=` never reaches the parent, and the EXIT trap walks an empty array.

## Fix

Each suite makes one root in the main shell (`TMPROOT`, or the suite's existing `VR_HOME`), the helper does `mktemp -d "$TMPROOT/kit.XXXXXX"`, and the trap removes the root. `tests/test-tmp-registry-subshell.sh` rejects the register-and-print helper.

## Green run

| Check | Command | Exit | Result |
|---|---|---|---|
| New lint | `bash tests/test-tmp-registry-subshell.sh` | 0 | 3 passed, 0 failed |
| Template guard | `bash tests/test-mktemp-template-guard.sh` | 0 | 11 passed, 0 failed |
| mktemp cleanup lint | `bash tests/test-mktemp-cleanup.sh` | 0 | 78 files, 89 sites, all guarded |
| Suite queue-board-flip | `bash tests/run-all.sh --only test-queue-board-flip` | 0 | ok |
| Suite reaper-delta | `bash tests/run-all.sh --only test-reaper-delta` | 0 | ok |
| Slowest suite | `bash tests/run-all.sh --only test-ceremony-fits-diff` | 0 | ok |

Verdict: PASS

## Negative control

Same two suites, same command, run from master and from this branch, each with a private empty `TMPDIR`:

| Tree | `kit.*` entries left in TMPDIR after the run |
|---|---|
| master | 27 |
| this branch | 0 |
| this branch, slowest suite | 0 |

The lint's own control plants the old helper in a fixture dir and must flag it (PASS), then plants the rooted helper and must not (PASS).

The lint's scan, run against `origin/master` where the suites still carry the register-and-print helper:

```
Command: git grep -lE 'TMPS\+=\(.*printf' origin/master -- 'tests/*.sh' | wc -l
Exit: 0
Output:
      24
Verdict: RED, as expected (master still leaks fixture dirs in 24 suites)
```

The same scan on this branch reports only the lint's own planted-fixture text (`tests/test-tmp-registry-subshell.sh`), which the lint excludes, and the recorded run above is GREEN.

## Not verified

The other 300-odd suites were not re-run. The 86 suites with a `mktemp` and no `rm` trap are a separate class and are not touched here.

## Recorded run

```
Command: bash tests/test-tmp-registry-subshell.sh
Exit: 0
Output:
  PASS R1: no tests/ helper registers a temp dir inside a command substitution
    PASS NC: the planted idiom is flagged
    PASS NC: the rooted helper is not flagged
    3 passed, 0 failed
```

```
Command: TMPDIR=<empty dir> bash tests/run-all.sh --only test-queue-board-flip   (then the same for test-reaper-delta)
Exit: 0
Output:
  master:       test-queue-board-flip ok / test-reaper-delta ok; entries left in TMPDIR matching kit.*: 27
  this branch:  test-queue-board-flip ok / test-reaper-delta ok; entries left in TMPDIR matching kit.*: 0
```

```
Command: grep -rnE 'TMPS\+=\(.*printf' --include='*.sh' tests | cut -d: -f1 | sort -u | wc -l   (run on master)
Exit: 0
Output:
  24
```

## Rollback

Test-only change with no runtime path and no state. `git revert` of the commit restores the old helpers; any leaked `kit.*` entries already in a host's TMPDIR are not touched by it.
