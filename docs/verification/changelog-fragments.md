# Verification: changelog-fragments

Two merge-collision fixes. A PR writes `changelog.d/<slug>.md` instead of editing `CHANGELOG.md`, and the committed `docs/reference/FEATURES.md` no longer carries the derived Specs and Tests columns that every test or spec PR rewrote.

## Green runs

### 1. Rollup: empty dir, one fragment, ordering, idempotent rerun, bad input

```text
Command: bash tests/test-fragments-rollup.sh
Exit: 0
Output:
ok - 1 no fragments: exit 0, CHANGELOG unchanged
ok - 2 one fragment lands after the last Added bullet
ok - 3 bullets follow file-name order
ok - 3b missing headings are created in canonical order
ok - 3c dev: bullets stay out of the changelog
ok - 4 rerun with --keep is byte-identical
ok - 4b rerun after the fold stays identical and the fragment is gone
ok - 4c a third run with nothing left is a no-op
ok - 6 an unknown tag lands under Changed with its tag kept
PASS=21 FAIL=0
Verdict: PASS
```

### 2. Registry: committed file has no Specs or Tests column

```text
Command: bash tests/test-registry-one-pass.sh
Exit: 0
Output:
ok - 8 committed projection has no Specs or Tests column
ok - 8 committed projection still carries Dispatched-by
ok - 8a adding a test and a spec naming a feature causes zero FEATURES.md drift
ok - 8b negative control: adding a new command still fails check RED
Results: 15 passed, 0 failed
Verdict: PASS
```

### 3. bin/release folds fragments and fails closed

```text
Command: bash tests/test-release.sh
Exit: 0
Output:
ok - a real cut folds the fragment into the new section and commits its deletion
ok - --dry-run keeps the fragment and leaves the tree clean
ok - a failing rollup aborts the release: VERSION, HEAD, tags and tree untouched
ok - negative control: without the rollup call the bad fragment does not stop the release
PASS=13 FAIL=0
Verdict: PASS
```

### 4. Repo check

```text
Command: bash scripts/check.sh
Exit: 0
Output:
owners: 19 paths, all have a row
Passed: 971 / 971
All meta tests passed.
check: all clear
Verdict: PASS
```

## Negative controls

### A. The old generator fails the new registry suites

```text
Command: git show 3cd56527:lib/registry/feature-registry.sh > lib/registry/feature-registry.sh && bash tests/run-all.sh --only registry --no-cache
Exit: 1
Output:
test-registry-one-pass                         FAIL (rc=1)
      | NOT ok - 8 the committed projection must not carry Specs or Tests columns
      | NOT ok - 8a adding a test or a spec should not drift FEATURES.md
test-registry-freshness-guard                  FAIL (rc=1)
test-registry-verbs                            FAIL (rc=1)
run-all: FAILED -> test-meta-docs-registry test-registry-freshness-guard test-registry-one-pass test-registry-verbs
Verdict: RED without the change
```

### B. Without the already-present skip, a rerun duplicates a bullet

```text
Command: bash tests/test-fragments-rollup.sh
Output:
ok - 4d negative control: dropping the dedupe line duplicates the bullet
```

## Before and after

| Measure | Before | After |
|---|---|---|
| `docs/reference/FEATURES.md` size | 35505 bytes | 23176 bytes |
| Columns that move when a test or spec is added | Specs, Tests | none |
| Ship-gate inputs | tests/*.sh, docs/specs, lib scripts, ... | lib scripts, commands, agents, skills, hooks |
| Files a feature PR edits for the changelog | `CHANGELOG.md` (shared) | `changelog.d/<slug>.md` (own file) |

## Rollback

Revert the PR. `CHANGELOG.md` was not edited, so nothing needs restoring there. To refresh the registry after a revert, run `bash lib/registry/feature-registry.sh generate`. To keep the new layout but see refs once, run `bash lib/registry/feature-registry.sh refs`.
