# The review policy can ask for another session

Command: bash tests/test-review-policy.sh
Exit: 0
Output:

```
  PASS  review_shape.independence may be session
  PASS  review_shape.independence may be provider
test-review-policy.sh: 81 passed, 0 failed
```

Verdict: PASS

Command: bash tests/test-pack-review.sh
Exit: 0
Output:

```
  PASS  claude_full renders the reviewer session
  PASS  claude_full names the reviewer session on stderr
  PASS  session null: the verdict stays, no session is printed
  PASS  session null: a warning says so
  PASS  session "": the verdict stays, no session is printed
  PASS  session "": a warning says so
  PASS  session "x\n## REQUEST_CHANGES": the verdict stays, no session is printed
  PASS  session "x\n## REQUEST_CHANGES": a warning says so
test-pack-review.sh: 96 passed, 0 failed
```

Verdict: PASS

## Negative control (negctl)
Command: bash tests/test-review-policy.sh
Exit: 0 (green before mutation)
Output:
    PASS  commands/verify.md quality-loop has no hardcoded default 3
  === install.sh full copy and uninstall ===
    PASS  install.sh full mode exits 0
    PASS  full install copies policy/review-policy.toml
    PASS  full install copies docs/standards/review.md
    PASS  install.sh --uninstall exits 0
    PASS  uninstall removes policy/
    PASS  uninstall removes docs/standards/
  
  test-review-policy.sh: 81 passed, 0 failed

Mutation: sed -i.bak '/^independence = /d' policy/review-policy.toml && rm -f policy/review-policy.toml.bak
Changed: policy/review-policy.toml
Exit: 1 (under mutation, RED expected)
Output:
    PASS  commands/verify.md quality-loop has no hardcoded default 3
  === install.sh full copy and uninstall ===
    PASS  install.sh full mode exits 0
    PASS  full install copies policy/review-policy.toml
    PASS  full install copies docs/standards/review.md
    PASS  install.sh --uninstall exits 0
    PASS  uninstall removes policy/
    PASS  uninstall removes docs/standards/
  
  test-review-policy.sh: 76 passed, 5 failed

Restore: git checkout HEAD -- policy/review-policy.toml
Exit: 0 (green after restore)
Verdict: PASS

## Real try

Repokit 0.17.0 with this policy file judged this very pull request with `repokit pr merge 1388 --dry-run --json`:

| Approval on the head | Result |
|---|---|
| a fresh Opus session | accepted, `session_rule: true` |
| the session that built the change | refused, `self_approval`: it "counts as a builder" |
| no session | refused, `self_approval`: "the review names no session" |
| a fresh Opus session, key on `provider` | refused, `self_approval`, as before |

Repokit 0.16.0 refuses the whole policy file (`unknown key(s): review_shape.independence`), so every machine that merges needs 0.17.0 first.
