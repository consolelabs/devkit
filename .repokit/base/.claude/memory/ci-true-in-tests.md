---
name: ci-true-in-tests
description: CI sets CI=true, which changes how test runners behave, so run the tests that way before you push.
---

Many runners read `CI=true`: watch mode turns off, snapshots are not written and a missing one fails, warnings can become errors, and color and prompts change. A test that passes on a laptop can fail in CI for this reason alone.

**Why:** the failure only shows after the push, and the log looks like a flaky test.

**How to apply:** run the project test command once as `CI=true <command>` before a push, and when a CI-only failure appears, rerun it locally with `CI=true` before you suspect the runner. Do not set `CI` in the test code to hide the difference.
