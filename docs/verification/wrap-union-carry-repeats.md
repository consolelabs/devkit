# Verification: wrap-union-carry-repeats

`wrap apply` and `wrap land` dropped an uncommitted line of a `merge=union` file when the same text already stood anywhere in the file. The pull carry and the stray carry now share one helper, `_union_new_lines`. It keeps every added line the old code kept, and adds the repeated lines that stand beside a new one.

## Green run

macOS, `/bin/bash` 3.2, BSD tools, git 2.56.1:

```text
Command: for t in tests/test-wrap*.sh tests/test-locale-temp-env-lint.sh; do /bin/bash $t; done; bash scripts/check.sh --static
Exit: 0
Output:
33 suites, exit 0 each
test-wrap-pull: all 287 passed
test-wrap-carry: all 183 passed
test-wrap-ci: all 214 passed
check: all clear
Verdict: PASS
```

Random check against the code before the change. 840 logs, with and without `---`, LF and CRLF, in which either side adds, lands or removes entries:

```text
text the old code kept and the new code does not: 0
new entries whole with the old code and broken with the new code: 0
new entries broken with the old code and whole with the new code: 324
new entries broken with both: 53
landed entry added again: 67 of 243 (old code: 46 of 243)
merge mark left in a file: 0
```

Five writes in a row, one apply after each, origin moving, on 20 logs of 5 kinds through the real CLI: no write lost. Origin holds the body of every entry with a heading or a date (old code: of none). For plain lines, lists and paragraphs origin gets the same number of lines as with the old code.

## Negative control

The same tests on the code before the change (`f9424759`):

```text
Command: /bin/bash tests/test-wrap-pull.sh; /bin/bash tests/test-wrap-carry.sh
Exit: 1
Output:
test-wrap-pull: 247 passed, 40 FAILED of 287
test-wrap-carry: 168 passed, 15 FAILED of 183
Verdict: RED, as expected
```

## Rollback

Revert the squash-merge commit. No config key and no stored state changes.
