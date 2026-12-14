# Verification -- perf-split-monolith-suites

## Green run

### 1. Split monolith suites (parity and wall-clock speedup)

Baseline (monolith, before split):
- `tests/test-ceremony-fits-diff.sh`: `rc=0 wall=626.92s PASS=59 FAIL=0`
- `tests/test-lanes-data.sh`: `rc=0 wall=354.78s PASS=106 FAIL=0`

Command:
```bash
bash tests/test-ceremony-fits-diff.sh
bash tests/test-lanes-data.sh
bash tests/run-all.sh --changed --time
```

Output:
```text
split test-ceremony-fits-diff (parallel wrapper): rc=0 wall=213.23s PASS=60 FAIL=0
split test-lanes-data (parallel wrapper): rc=0 wall=175.81s PASS=106 FAIL=0

run-all: --changed against 9adee5e1: 16 changed files -> 47 suites (24 named, the rest always-on)
test-ceremony-fits-diff-floor                  ok (128s)
test-ceremony-fits-diff-mutations-core         ok (101s)
test-ceremony-fits-diff-mutations-review       ok (113s)
test-ceremony-fits-diff-workflow               ok (175s)
test-lanes-data-core                           ok (61s)
test-lanes-data-exempt-sqli                    ok (189s)
test-lanes-data-ship                           ok (120s)
test-meta-docs-registry                        ok (20s)
test-registry-freshness-guard                  ok (33s)
test-registry-one-pass                         ok (3s)
test-registry-verbs                            ok (4s)
run-all: all 47 suites passed, 0 skipped for missing tooling
```

Exit: 0

### 2. Contributor check (`scripts/check.sh`)

Command:
```bash
bash scripts/check.sh
```

Output:
```text
feature-registry: docs/reference/FEATURES.md is fresh
Passed: 971 / 971
All meta tests passed.
check: all clear
```

Exit: 0

## NEGATIVE CONTROL

1. Overflow stability + real drift detection in `tests/test-registry-one-pass.sh` (cases 8a-8d):
   - Adding a 5th test file sorting past the top-3 cap produces zero `FEATURES.md` drift (`check` exits 0).
   - Adding a new command, removing an existing command, or breaking a row in `FEATURES.md` fails `feature-registry.sh check` RED (exit 1).
2. Mutated-lib negative controls in `tests/test-ceremony-fits-diff-mutations-core.sh` and `tests/test-ceremony-fits-diff-mutations-review.sh`:
   - Every Rule A guard is mutated off in a temp copy of `lib/classify/lane-classify.sh` and `lib/gate/ship-rules.sh`, verifying the split sub-suites go RED (`FAIL`) when any guard is disabled.

Command:
```bash
bash tests/test-registry-one-pass.sh
```

Output:
```text
ok - 8a adding a 5th test past the top-3 cap causes zero FEATURES.md drift
ok - 8b negative control: adding a new command still fails check RED
ok - 8c negative control: removing a command still fails check RED
ok - 8d negative control: breaking a row still fails check RED
Results: 13 passed, 0 failed
```

Exit: 1 (planted command add/remove/row-edit inside `feature-registry.sh check` fails RED; outer harness passes 13/13)

Verdict: RED (planted drift and mutated guards fail as expected)

Verdict: PASS
