# Proof of done: formal (TLA+ check)

Run id: `kit-formal-tla`. Lane: normal. Type: spec-feature, behavioral. Contract owed: the real primary flow run end to end, plus a negative control. The full record, including a run on a real adopter's models and Go conformance tests, is `docs/verification/kit-formal-tla-verification.md`.

## Green run

```
Command: bash tests/test-formal-tla.sh
Exit: 0
Output (excerpt):
  PASS pass: both controls are RED
  PASS clean spec fails: exit 1
  PASS a control that passes: exit 1
  PASS a parse error is never a refutation: exit 1
  PASS missing everystate WITH --require: exit 2 (fails closed)
  PASS live: clean spec passes and both controls are refuted: exit 0
  PASS live negative control: a control that no longer fails is caught (exit 1)
  Results: 74 passed, 0 failed, 74 total
Verdict: PASS
```

Without a real `everystate` on PATH (CI) the 6 live cases are skipped and 68 of 68 run.

## Negative control (negctl)

```
Command: bash tests/test-formal-tla.sh
Mutation: in expect_red, the test `[ "$CODE" -ne "$want" ] || { ... [ "$got" != "$name" ] ...; }` replaced by `[ "$CODE" -eq 0 ]`
Changed: lib/formal/tla.sh
Exit: 1 (under mutation, RED expected)
Output:
  FAIL a parse error is never a refutation: exit 1 -- rc=0
  FAIL a parse error is never a refutation: 2 FAIL rows
  FAIL a refutation of a different property does not count: exit 1 -- rc=0
  Results: 71 passed, 3 failed, 74 total

Restore: the original file, byte for byte (cmp)
Exit: 0 (green after restore)
Verdict: PASS
```

A second mutation (the final `exit 1` made unreachable) turns 17 assertions red (57 passed). Both restored (`cmp`).

## Not proven

- The conform step runs whatever command the repo names; a trace checker that accepts every trace passes it. The repo's own tests must feed a trace the model forbids and require the refusal (the adopter's tests do).
- `everystate` versions other than 0.4.1 warn and run; exit codes could differ.
