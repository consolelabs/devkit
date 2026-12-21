# Verification -- review-cost-rules

Adds `size.builder_target_lines`, `[reviewers]` and `[spec]` to `policy/review-policy.toml`, with schema checks and 3 negative controls in `tests/test-review-policy.sh`.

## Green run

```
Command: bash tests/test-review-policy.sh
Exit: 0
Output:
  PASS  missing reviewers.pick_rule fails (INVALID: reviewers.pick_rule: missing required key)
  PASS  missing spec.acceptance_commands_required fails (INVALID: spec.acceptance_commands_required: missing required key)
  PASS  builder_target_lines over split_over_lines fails (INVALID: size.builder_target_lines (3000) must be > light_max_lines and <= split_over_lines)
test-review-policy.sh: 76 passed, 0 failed
Verdict: PASS
```

## Negative control

The same test run against the policy file as it was before this change (no new keys) must fail.

```
Command: REVIEW_POLICY_FILE=<policy at master> bash tests/test-review-policy.sh
Exit: 1
Output:
  FAIL  policy/review-policy.toml passes strict schema and exact contract values
  FAIL  missing reviewers.pick_rule fails (rc=1, want 'reviewers.pick_rule: missing required key', got 'INVALID: size.builder_target_lines: missing required key')
  FAIL  missing spec.acceptance_commands_required fails (rc=1, want 'spec.acceptance_commands_required: missing required key', got 'INVALID: size.builder_target_lines: missing required key')
test-review-policy.sh: 73 passed, 3 failed
Verdict: RED, as expected
```
