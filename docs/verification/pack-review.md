# Verification: packed two-pass PR review
A green run, the real run on pilot PR 128 (before the check list and later fixes), then negative controls (each change removed, then restored).
```
Command: bash tests/test-pack-review.sh
Exit: 0
Output:
test-pack-review.sh: 72 passed, 0 failed
Verdict: PASS
Command: lib/review/pack-review.sh dwarvesf/ai-for-enterprise-pilot#128 --sha b9475dadfc36d91c38ca90f6d6c2bc2578ce9176
Exit: 1
Output:
pack-review: tokens pass A 77414, pass B 79093, total tokens 156507
blockers reply.go:99 and reply.go:97: the name-order defect
Command: bash tests/test-pack-review.sh   # cleanup does not kill the pass groups
Exit: 1
Output:
  FAIL  no pass child is left
test-pack-review.sh: 71 passed, 1 failed
Verdict: RED
Command: bash tests/test-pack-review.sh   # the earlier risky-path rule
Exit: 1
Output:
  FAIL  SECURITY.md routes to gemini
  FAIL  a binary file routes to gemini
test-pack-review.sh: 60 passed, 12 failed
Verdict: RED
Command: bash tests/test-pack-review.sh   # tool-call rejection replaced with true
Exit: 1
Output:
  FAIL  a tool call exits 2 even with an APPROVE after it
Verdict: RED
```
