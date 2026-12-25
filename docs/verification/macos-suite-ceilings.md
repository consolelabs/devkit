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

The limit of each suite, read with `suite_timeout` from `tests/run-all.sh`. `before` is the data file on master and is the negative control.

```
Command: bash limits.sh   # sources suite_timeout from tests/run-all.sh, default 300, floor 300
Exit: 0
Output:
before test-lanes-data-exempt-sqli 300
before test-ceremony-fits-diff-mutations-core 300
before test-wrap-land 600
after test-lanes-data-exempt-sqli 600
after test-ceremony-fits-diff-mutations-core 520
after test-wrap-land 600
Verdict: PASS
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
