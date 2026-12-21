# Verification: packed two-pass PR review

## Green run

```
Command: bash tests/test-pack-review.sh
Exit: 0
Output:
test-pack-review.sh: 55 passed, 0 failed
Verdict: PASS
```

## Real run on pilot PR 128 (before the check list and same-family row)

```
Command: lib/review/pack-review.sh dwarvesf/ai-for-enterprise-pilot#128 --sha b9475dadfc36d91c38ca90f6d6c2bc2578ce9176
Exit: 1
Output:
pack-review: tokens pass A 77414, pass B 79093, total tokens 156507
blockers reply.go:99 and reply.go:97: the name-order defect
```

## Negative control: tool rejection and the path rule removed, then restored

```
Command: bash tests/test-pack-review.sh
Exit: 1
Output:
  FAIL  a tool call exits 2 even with an APPROVE after it
  FAIL  a tool call is named
  FAIL  the same PR on a secrets path routes to gemini
test-pack-review.sh: 52 passed, 3 failed
Verdict: RED
```
