# Verification: ci-summary mock server port wait

Surface: headless test, no visible surface.

`tests/test-ci-summary.sh` started a mock Jobs API server on port 0 and waited at most 4 s for its port file. On a loaded macOS runner python took longer, and the suite failed with "mock HTTP server failed to bind port". The wait is now `wait_for_port`: up to 30 s, and it fails at once when the server process has died.

## Green run

Command: `bash tests/test-ci-summary.sh`
Exit: 0
Output:
  ok: wait_for_port: a server that needs 1.5 s to start is found
  ok: wait_for_port: a server that died fails at once, not after the full wait
  ok: negative control: a wait shorter than the start time misses the port
test-ci-summary: all 45 passed
Verdict: PASS

## Negative control

The same helper with the old failure mode: a server that needs 2 s and a 1 s cap.

Command: `bash /tmp/nc-wfp.sh tests/test-ci-summary.sh`
Exit: 1
Output:
wait_for_port with a 1 s cap and a 2 s server: exit 1, port file present after the wait: no
Verdict: PASS (the short cap misses the port, as the negative control expects)
