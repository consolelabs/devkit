# Verification: lane-classify-many-files

`lane-classify.sh explain --files` started several greps for each file, so the ship gate ran past its 25 seconds on a pull request with about 300 files. Each kind of hard path now reads the whole list in one grep. Headless, no visible surface.

## Run

```
Commit: 57a412e0c92a1c9cf6350fb3d834822d6f99b128
Command: bash tests/test-lane-classify.sh
Exit: 0
Output:
  PASS 30 and 300 paths start the same number of tools (71)
  time for 300 paths: 0.217 s (printed, not asserted; the goal is under 2)
  === 65/65 passed, 0 failed ===
Verdict: PASS
```

The same file also passes under bash 3.2.57: 65 of 65. Thirty runs, six at once on four cores, all pass.

## Negative control

The same tests with the `lane-classify.sh` of `origin/master`:

```
Command: bash tests/test-lane-classify.sh
Exit: 1
Output:
  FAIL started tools grow with the paths: 999 for 30, 9639 for 300
  time for 300 paths: 22.469 s (printed, not asserted; the goal is under 2)
  === 64/65 passed, 1 failed ===
Verdict: RED
```

## Old answers against new answers

Both versions of `_files_hard_hit` read the same generated path lists: mixed kinds, exempt paths, extra patterns, a pattern that does not compile, glob characters, tabs, bytes that are not UTF-8. Text and exit code are equal for every list.

| Shell | Locale | Lists | Lists with a hit | Different answers |
|---|---|---|---|---|
| bash 5.2 | default, C, C.UTF-8 | 600 | 312 | 0 |
| bash 3.2 | default | 200 | 108 | 0 |

## Errors

When the grep over the whole list fails, each path is asked alone, as before. The same holds when grep forces color. A failed scan therefore costs time, not a hit. An exported `nullglob` drops no `[id]` path. Tests pin all three.

## Rollback

Revert the commit. No config, data or interface changed.
