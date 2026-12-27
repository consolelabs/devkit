# Verification: wrap-union-carry-repeats

`wrap apply` and `wrap land` dropped an uncommitted line of a `merge=union` file when the same text already stood anywhere in the file. The pull carry and the stray carry now compare entry by entry through one helper, `_union_new_lines`.

## Green run

Linux, a user that is not root, git 2.55.0 (the `land` fixtures need a `git worktree repair` newer than 2.43):

```text
Command: bash tests/test-wrap-pull.sh
Exit: 0
Output: test-wrap-pull: all 234 passed

Command: bash tests/test-wrap-carry.sh
Exit: 0
Output: test-wrap-carry: all 174 passed

Command: bash tests/test-wrap-land.sh
Exit: 0
Output: test-wrap-land: all 894 passed

Command: bash tests/test-wrap-apply.sh
Exit: 0
Output: test-wrap-apply: all 469 passed

Command: bash tests/test-wrap-log.sh
Exit: 0
Output: test-wrap-log: all 145 passed
Verdict: PASS
```

Both the pull and the carry suite also pass under bash 3.2.57. A random check of 1500 logs (entries new, landed, or from origin; with and without a separator) found no lost and no doubled line; 250 more passed with each of gawk, the one true awk and busybox awk. The old code failed 116 of the same 250.

## Negative control

The new tests against the code before the change:

```text
Command: bash tests/test-wrap-pull.sh
Exit: 1
Output:
FAIL repeat anchored: J.md holds exactly the wanted lines
FAIL repeat two-entries: J.md holds exactly the wanted lines
FAIL repeat landed-plus-one: J.md holds exactly the wanted lines
FAIL repeat other-entry: J.md holds exactly the wanted lines
FAIL repeat no-anchor-one-line: J.md holds exactly the wanted lines
FAIL repeat no-anchor-other: J.md holds exactly the wanted lines
test-wrap-pull: 213 passed, 21 FAILED of 234
Verdict: RED, as expected

Command: bash tests/test-wrap-carry.sh
Exit: 1
Output:
FAIL repeat anchored: the branch holds exactly the wanted lines
FAIL repeat two-entries: the branch holds exactly the wanted lines
FAIL repeat landed-plus-one: the branch holds exactly the wanted lines
FAIL repeat other-entry: the branch holds exactly the wanted lines
FAIL repeat no-anchor: the branch holds exactly the wanted lines
FAIL repeat no-anchor-one-line: the branch holds exactly the wanted lines
test-wrap-carry: 162 passed, 12 FAILED of 174
Verdict: RED, as expected
```

The landed, moved-line and board-flip cases pass on the old code too; they guard what must stay. Each rule of the new code was also broken alone, and the pull suite went red each time: `--diff3` 4 failed checks, the diff slide 1, moved lines 2, the landed filter 2, the entry match 2, the place match 2.
