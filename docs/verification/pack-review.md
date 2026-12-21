# Verification: packed two-pass PR review

`lib/review/pack-review.sh` packs a PR's description, cited design docs, checks, diff and touched files. Two tool-free calls judge the pack and the script merges them.

## Runs

| Command | Exit | Output | Verdict |
|---|---|---|---|
| `bash tests/test-pack-review.sh` | 0 | `49 passed, 0 failed` | Verdict: PASS |
| `bash tests/test-review-policy.sh` | 0 | `77 passed, 0 failed` | Verdict: PASS |
| `bash tests/test-mutation-smoke.sh` | 0 | `TOTAL: 32 PASS: 32 FAIL: 0` | Verdict: PASS |
| `bash tests/test-meta.sh` | 0 | `All meta tests passed.` | Verdict: PASS |
| `lib/review/pack-review.sh dwarvesf/ai-for-enterprise-pilot#128 --sha b9475dadfc36d91c38ca90f6d6c2bc2578ce9176` | 1 | see below | Verdict: PASS |

## Green run

```
Command: bash tests/test-pack-review.sh
Exit: 0
Output:
test-pack-review.sh: 49 passed, 0 failed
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

## Findings about `agy` print mode

- It ran a shell command with no approval. The script passes deny rules for every tool group, and `agy` then reported `permission check failed`.
- It also exits 2 on any tool step in the event stream.
- It takes a large prompt on stdin only as `--input-format stream-json`, so the script uses stream output, not `--output-format json`.
