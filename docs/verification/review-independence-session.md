# The review policy can ask for another session

```
Command: bash tests/test-review-policy.sh
Exit: 0
Output: 81 passed, 0 failed (also with the key switched to "provider")

Command: bash tests/test-pack-review.sh
Exit: 0
Output: 96 passed, 0 failed
```

Negative control: the same two tests on the code of master both exit 1. They miss `review_shape.independence` in the policy, and `claude_full names the reviewer session on stderr` fails.

Verdict: PASS

The merge gate itself is in Repokit and has its own tests. A Repokit that does not know the key refuses the whole policy file, so it must be updated first on every machine that merges.
