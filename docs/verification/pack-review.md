# Verification: packed two-pass PR review

`lib/review/pack-review.sh` packs a PR's description, cited design docs, checks, diff and touched files. Two tool-free calls judge the pack and the script merges them.

## Green run

```
Command: bash tests/test-pack-review.sh
Exit: 0
Output:
test-pack-review.sh: 55 passed, 0 failed
Verdict: PASS
```

## Real run

One run, expected exit 1. It ran before the CI check list was added to the pack.

```
pack-review: 75929 bytes, head b9475dadfc36d91c38ca90f6d6c2bc2578ce9176, antigravity/gemini-4-neon, 2 passes
pack-review: tokens pass A 77414, pass B 79093, total tokens 156507
## REQUEST_CHANGES at b9475dadfc36
apps/hub/packs/suppliers/reply.go:99 an agreed name is stripped first and hides a longer hidden supplier name
apps/hub/packs/suppliers/reply.go:97 agreed names stripped in slice order raise a false hidden_supplier finding
```

The two blocker lines are shortened from the script's output. Both are the name-order defect.

## Negative control

The tool-call rejection was replaced with `true` in `pack-review.sh`, then restored.

```
Command: bash tests/test-pack-review.sh
Exit: 1
Output:
  FAIL  a tool call exits 2 even with an APPROVE after it
  FAIL  a tool call is named
test-pack-review.sh: 47 passed, 2 failed
Verdict: RED
```
