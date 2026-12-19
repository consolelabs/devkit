# Watchkeeper rename

Two comments in `tests/test-no-personal-paths.sh` no longer use the monitor's old name. The test logic does not change.

## Green runs

Command: `bash tests/test-no-personal-paths.sh`
Exit: 0
Output:

```
ok - no bare monitor-system name outside dated records
ok - negative control: strict scan flags planted tenant names (first, middle and last pattern)
ok - negative control: monitor name flags in live docs, exempt in dated records

Passed: 5 / 5
All no-personal-paths tests passed.
```

Verdict: PASS

Command: `test-no-old-product-name.sh --all` from consolelabs/watchkeeper
Exit: 0
Output:

```
old-name guard: clean, 1687 live files
```

Verdict: PASS

## Negative control

Command: the same test after one README line gets the old name
Exit: 1
Output:

```
NOT ok - monitor-system name still present outside dated records:
README.md:105

Passed: 4 / 5
1 test(s) failed.
```

Verdict: RED, as expected

## Rollback

Revert the PR.
