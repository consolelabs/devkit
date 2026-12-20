# Verification: mac-small-lane

A PR that touches a macOS path now runs one small macOS job instead of the macOS half of the matrix. A push to `master` runs Linux only. The full macOS suite runs nightly, on `v*` tags, on manual dispatch and on a PR with the `macos` label.

```
event / PR                                 macOS job
push to master                             none
v* tag, nightly, dispatch                  full (2 shards)
ready PR with label `macos`                full (ubuntu takes the sharded lane too)
ready PR touching a macOS path             small (tests/lib/macos-small.sh)
ready PR, diff unreadable                  small
draft PR, any other PR                     none
```

## Green run

```
Command: bash tests/test-ci-test-workflow.sh
Exit: 0
Output:
  ok: PR touching install.sh runs ubuntu-latest and the small macOS job
  ok: push to master runs ubuntu-latest only
  ok: push of a v* tag runs the full suite on both OSes
  ok: PR touching hooks/x.sh -> macos=skip
  ok: summary macos=small small=cancelled -> exit 1
test-ci-test-workflow: all 148 passed

Command: bash tests/test-macos-small.sh
Exit: 0
Output:
  ok: a removed suite is reported
  ok: run-all --suites refuses a missing suite
test-macos-small: all 10 passed

Command: actionlint -shellcheck shellcheck .github/workflows/test.yml
Exit: 0
Output:
(no findings)
Verdict: PASS
```

## Negative control

The new tests against the old planner (`git show 3acfe6e7:tests/lib/ci-plan.sh`) in a scratch copy.

```
Command: bash <scratch>/tests/test-ci-test-workflow.sh
Exit: 1
Output:
  FAIL: push to master runs ubuntu-latest only
  FAIL: PR touching install.sh -> want macos=small, got 'run'
test-ci-test-workflow: 123 passed, 25 FAILED
Verdict: RED without the change
```
