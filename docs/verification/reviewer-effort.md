# Verification: effort on the Claude reviewer roles, answering model on security reviews

| Run | Change under test | Result |
|---|---|---|
| green | this branch | pack-review 79/0, review-policy 77/0 |
| control 1 | policy with every `effort` removed | RED |
| control 2 | `pack-review.sh` from master | RED |

```
Command: bash tests/test-pack-review.sh; bash tests/test-review-policy.sh
Exit: 0
Output:
test-pack-review.sh: 79 passed, 0 failed
test-review-policy.sh: 77 passed, 0 failed
Verdict: PASS
Command: both suites   # negative control: every effort key removed from the policy
Exit: 1
Output:
  FAIL  agy gets the policy effort
  FAIL  claude_light gets effort medium
  FAIL  claude_full gets effort high
  FAIL  claude_same gets effort high
test-pack-review.sh: 75 passed, 4 failed
  FAIL  policy/review-policy.toml passes strict schema and exact contract values
test-review-policy.sh: 76 passed, 1 failed
Verdict: RED
Command: bash tests/test-pack-review.sh   # negative control: pack-review.sh from master
Exit: 1
Output:
  FAIL  claude_full gets effort high
  FAIL  claude_full renders both answering models
  FAIL  claude_full names both models on stderr
  FAIL  a risky-path claude run names the models
test-pack-review.sh: 75 passed, 4 failed
Verdict: RED
Command: claude -p --output-format json --model sonnet --effort medium   # one real call, prompt "Reply ok"
Exit: 0
Output:
{"is_error":false,"models":["claude-sonnet-5-6"]}
Verdict: PASS
```
