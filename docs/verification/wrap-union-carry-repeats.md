# Verification: wrap-union-carry-repeats

`wrap apply` and `wrap land` dropped an uncommitted line of a `merge=union` file when the same text already stood anywhere in the file. The pull carry and the stray carry now compare entry by entry through one helper, `_union_new_lines`. A comparison that fails gives the local copy back.

## Green run

Linux, a user that is not root, git 2.55.0 (the `land` fixtures need a `git worktree repair` newer than 2.43):

```text
Command: for t in pull carry land apply log; do bash tests/test-wrap-$t.sh; done
Exit: 0
Output:
test-wrap-pull: all 275 passed
test-wrap-carry: all 180 passed
test-wrap-land: all 894 passed
test-wrap-apply: all 469 passed
test-wrap-log: all 145 passed
Verdict: PASS
```

The pull and carry suites also pass under bash 3.2.57.

Random check, logs in which either side adds, lands or removes entries, against the code before the change:

```text
7200 logs (headings, sub-headings, dated entries, paragraphs; with and without ---)
old code kept a new entry whole and the new code does not: 0
new code keeps a new entry whole and the old code does not: 3203
new entries not whole: 0; entries that landed and were added again: 0
origin entries damaged: 0; wrong counts in files with ---: 0
```

250 more with each of gawk, the one true awk, busybox awk and bash 3.2.57: the same zeros.

## Negative control

The tests on the code before the change, and the later ones on the first version of the fix (`43e469d`):

```text
Command: bash tests/test-wrap-pull.sh; bash tests/test-wrap-carry.sh
Exit: 1
Output:
before the change: test-wrap-pull: 235 passed, 40 FAILED of 275
before the change: test-wrap-carry: 163 passed, 17 FAILED of 180
43e469d: test-wrap-pull: 246 passed, 29 FAILED of 275
43e469d: test-wrap-carry: 174 passed, 6 FAILED of 180
Verdict: RED, as expected
```

Each rule was also broken alone, and a suite went red each time.
