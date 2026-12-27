# Verification: wrap-union-carry-repeats

`wrap apply` and `wrap land` dropped an uncommitted line of a `merge=union` file when the same text already stood anywhere in the file. The pull carry and the stray carry now share one helper, `_union_new_lines`. It keeps every added line the old code kept, and adds the repeated lines that stand beside a new one.

## Green run

macOS, `/bin/bash` 3.2, BSD tools, git 2.56.1:

```text
Command: for t in pull carry land apply log; do /bin/bash tests/test-wrap-$t.sh; done; bash scripts/check.sh --static; bash tests/test-locale-temp-env-lint.sh
Exit: 0
Output:
test-wrap-pull: all 279 passed
test-wrap-carry: all 181 passed
test-wrap-land: all 894 passed
test-wrap-apply: all 469 passed
test-wrap-log: all 145 passed
check: all clear
test-locale-temp-env-lint.sh: 5 passed, 0 failed
Verdict: PASS
```

Random check against the code before the change. 1060 logs, with and without `---`, LF and CRLF, in which either side adds, lands or removes entries:

```text
text the old code kept and the new code does not: 0
new entries whole with the old code and broken with the new code: 0
new entries broken with the old code and whole with the new code: 433
new entries broken with both: 44
landed entry added again: 85 of 309 (old code: 56 of 309)
merge mark left in a file: 0
```

Whole loop through the real CLI on 28 of these logs (apply, merge the carry branch, apply again, nobody writing): 27 stop after at most one carry, 1 after two.

## Negative control

The same tests on the code before the change (`f9424759`):

```text
Command: /bin/bash tests/test-wrap-pull.sh; /bin/bash tests/test-wrap-carry.sh
Exit: 1
Output:
test-wrap-pull: 239 passed, 40 FAILED of 279
test-wrap-carry: 166 passed, 15 FAILED of 181
Verdict: RED, as expected
```

## Rollback

Revert the squash-merge commit. No config key and no stored state changes.
