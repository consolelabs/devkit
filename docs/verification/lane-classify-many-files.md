# Verification: lane-classify-many-files

`lane-classify.sh explain --files` started several greps for each file, so the ship gate ran past its 25 seconds on a pull request with about 300 files. Each kind of hard path now reads the whole list in one grep. Headless, no visible surface.

## Run

```
Commit: b8aa47ae3c89b2170ef76b41657bb243b4562c99
Command: bash tests/test-lane-classify.sh
Exit: 0
Output:
  PASS 30 and 300 paths start the same number of tools (85)
  time for 300 paths: 0.244 s (printed, not asserted; the goal is under 2)
  === 71/71 passed, 0 failed ===
Verdict: PASS
```

The same file also passes under bash 3.2.57: 71 of 71. Thirty runs, six at once on four cores, all pass.

## Negative control

The same tests with the `lane-classify.sh` of `origin/master`:

```
Command: bash tests/test-lane-classify.sh
Exit: 1
Output:
  FAIL started tools grow with the paths: 999 for 30, 9639 for 300
  time for 300 paths: 21.542 s (printed, not asserted; the goal is under 2)
  === 70/71 passed, 1 failed ===
Verdict: RED
```

## Old answers against new answers

Both versions of `_files_hard_hit` read the same generated path lists: mixed kinds, exempt paths, extra patterns, a pattern that does not compile, glob characters, tabs, bytes that are not UTF-8. No hit of the old code is lost.

| Shell | Locale | Lists | Old hits | Equal | Stricter | Lost |
|---|---|---|---|---|---|---|
| bash 5.2 | C | 250 | 131 | 250 | 0 | 0 |
| bash 5.2 | C.UTF-8 | 500 | 254 | 493 | 7 | 0 |
| bash 3.2 | default | 250 | 147 | 250 | 0 | 0 |

The 7 stricter answers all name a path with a byte that is not UTF-8. The second scan with `LC_ALL=C` finds it, the old code did not. An extra pattern that counts characters, such as `^docs/..[.]md$`, can also hit more in that scan, since it counts bytes. Both only make the gate stricter.

## Errors

When the grep over the whole list fails, each path is asked alone, as before. The same holds when grep forces color, prints a bare count or prints nothing. An inherited `GREP_OPTIONS` such as `-m1` does not reach the list scan. A failed scan therefore costs time, not a hit. An exported `nullglob` drops no `[id]` path. BSD grep in a UTF-8 locale skips a line with an invalid byte and reports no error, so the scan for hits runs again with `LC_ALL=C`. Tests pin each case; the one for BSD grep uses a shim.

## Rollback

Revert the commit. No config, data or interface changed.
