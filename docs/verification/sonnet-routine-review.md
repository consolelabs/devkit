# Verification: routine Claude reviews run on Sonnet

| Run | Change under test | Result |
|---|---|---|
| green | this branch | pack-review 79/0, review-policy 77/0 |
| control | policy from master, new tests | RED |

```
Command: bash tests/test-review-policy.sh; bash tests/test-pack-review.sh
Exit: 0
Output:
test-review-policy.sh: 77 passed, 0 failed
test-pack-review.sh: 79 passed, 0 failed
Verdict: PASS
Command: both suites   # negative control: policy/review-policy.toml from master
Exit: 1
Output:
  FAIL  policy/review-policy.toml passes strict schema and exact contract values
test-review-policy.sh: 76 passed, 1 failed
  FAIL  claude_same runs the policy model
test-pack-review.sh: 78 passed, 1 failed
Verdict: RED
```

Not covered: no measurement of how many blockers a Sonnet reviewer catches.
