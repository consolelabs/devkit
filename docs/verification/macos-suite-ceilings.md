# Verification: two slow suites get a longer time limit

A nightly run on a slow hosted macOS runner killed `test-lanes-data-exempt-sqli` at 300 seconds. No assertion failed. The next slowest suite without its own limit, `test-ceremony-fits-diff-mutations-core`, finished at 258 seconds in the same job.

Time of `test-lanes-data-exempt-sqli` on hosted macOS, from the nightly logs:

| Nightly | Seconds |
|---|---|
| 19 Dec | 111 |
| 20 Dec | 130 |
| 21 Dec | 123 |
| 23 Dec | 151 |
| 24 Dec | 283 |
| 25 Dec | killed at 300 |

The rule in the data file is a limit of at least 2 x the worst clean time. `check-limits.sh` reads each limit with `suite_timeout` from `tests/run-all.sh`:

```bash check-limits.sh
# usage: check-limits.sh <ref>   exit 1 when a suite's limit, as run-all.sh reads it, is under 2 x its worst clean time
T="$(mktemp -d)"; mkdir "$T/bin"; git show "$1:bin/test-affected.timeouts" > "$T/bin/test-affected.timeouts"
sed -n '/^suite_timeout() {/,/^}/p' tests/run-all.sh > "$T/fn.sh"; . "$T/fn.sh"
KIT_DIR="$T"; TIMEOUT_SECS=300; RUN_ALL_TIMEOUT_FLOOR_SECS=300; rc=0
while read -r s worst; do l="$(suite_timeout "$s")"
  if [ "$l" -ge $((2 * worst)) ]; then echo "PASS $s limit $l, worst clean time $worst"; else echo "FAIL $s limit $l, worst clean time $worst"; rc=1; fi
done <<'S'
test-lanes-data-exempt-sqli 283
test-ceremony-fits-diff-mutations-core 258
S
exit $rc
```

```
Command: bash check-limits.sh HEAD
Exit: 0
Output:
PASS test-lanes-data-exempt-sqli limit 600, worst clean time 283
PASS test-ceremony-fits-diff-mutations-core limit 520, worst clean time 258
Verdict: PASS
```

```
Command: bash check-limits.sh origin/master   # negative control: the data file without this change
Exit: 1
Output:
FAIL test-lanes-data-exempt-sqli limit 300, worst clean time 283
FAIL test-ceremony-fits-diff-mutations-core limit 300, worst clean time 258
Verdict: RED
```

```
Command: bash tests/test-run-all-timeout.sh
Exit: 0
Output:
[7] a listed suite takes its ceiling from bin/test-affected.timeouts; unlisted suites and an explicit env keep the global one
  ok: listed suite 900, unlisted 300, explicit RUN_ALL_TIMEOUT_SECS wins for all
[8] a suite over its listed ceiling prints TIMEOUT with that limit, not the global one
  ok: TIMEOUT (1s) from the data file, no FAILED line
test-run-all-timeout: all 17 passed
Verdict: PASS
```

The suite itself did not get slower. The 23 Dec commit (1c98be59) and the 25 Dec commit (ba5f7b26) ran side by side on one busy Mac, load average 60, and were stopped after 110 seconds. Each had passed 33 cases with no failure.

Not proven here: a full nightly on hosted macOS with the new limits. If the suite comes near 600 seconds there, look at the suite or the runner; do not raise the limit again.

## A third suite: `test-ship-gate-push-guard`

The nightly runs of 22 and 27 December killed it at 600 seconds. No assertion failed. Its limit was 600, and it needs almost that long on hosted macOS:

| Nightly | Seconds |
|---|---|
| 21 Dec | 479 |
| 22 Dec | killed at 600 |
| 23 Dec | 492 |
| 24 Dec | 575 |
| 25 Dec | 590 |
| 26 Dec | 485 |
| 27 Dec | killed at 600 |

The limit is now 1200, over 2 x 590. `tests/run-all.timings.macos` gets the median, 492 in place of 150, so the suite starts first and the two shards stay even. The same check as above with the line `test-ship-gate-push-guard 590`:

```
Command: bash check-limits.sh HEAD
Exit: 0
Output:
PASS test-ship-gate-push-guard limit 1200, worst clean time 590
Verdict: PASS
```

```
Command: bash check-limits.sh origin/master   # negative control: the data file without this change
Exit: 1
Output:
FAIL test-ship-gate-push-guard limit 600, worst clean time 590
Verdict: RED
```

Not proven here: a full nightly on hosted macOS with the new limit.
