# Verification: devkit-ci-speed

Headless CI workflow speedup for `.github/workflows/test.yml` (fast `lint` job, weight-based PR lane and dynamic fast sharding via `tests/lib/ci-plan.sh`, draft-gated macOS PR runs, and nightly `schedule`): headless, no visible surface.

## Green runs

### 1. Workflow and script lint (actionlint + shellcheck)

```text
Command: actionlint -shellcheck shellcheck .github/workflows/test.yml && shellcheck -S warning tests/lib/ci-plan.sh tests/test-ci-test-workflow.sh
Exit: 0
Output:
LINT_OK
Verdict: PASS
```

### 2. CI workflow planner, matrix, and YAML security suite

```text
Command: bash tests/test-ci-test-workflow.sh
Exit: 0
Output:
[1] Weight calculation and fast shard thresholds
  ok: small diff (30s <= 180s) -> fast, 1 shard
  ok: medium heavy wrap/hooks diff (349s in 181..400s) -> fast, 2 shards
  ok: max fast boundary 600s -> fast, 3 shards
  ok: exact boundary 601s (>600s) -> sharded 5-shard matrix
[2] Unlisted default 10s, zero-second entry, module suites, and shard clamping
  ok: unlisted suite defaults to 10s, listed 0s counts as 0s, module suite resolves id
  ok: single 210s suite clamps fast_shard_total to 1 (no empty shards)
[3] Draft PR OS gating and non-PR full matrix
  ok: draft pull_request runs ubuntu-latest only
  ok: ready pull_request runs ubuntu-latest and macos-latest
  ok: non-PR event (schedule) runs sharded on both OSes even if PR_DRAFT=true
[4] Negative controls: malformed/unresolvable base and runner errors fall back to sharded
  ok: negative control: unresolvable BASE_SHA falls back to sharded
  ok: negative control: runner non-suite fallback line falls back to sharded
[5] GITHUB_OUTPUT format and real run-all.sh --changed + --shard integration
  ok: GITHUB_OUTPUT emits valid JSON arrays for fast_shards and matrix_os
  ok: real run-all.sh --changed + --shard 1/2,2/2 matches ci-plan.sh weight (192s -> 2 shards)
[6] Workflow YAML invariants and negative controls
  ok: live .github/workflows/test.yml passes all YAML and security invariants
  ok: actionlint + shellcheck pass on .github/workflows/test.yml
  ok: negative control rejected: unpinned action tag @v4
  ok: negative control rejected: excess contents: write permission
  ok: negative control rejected: missing nightly schedule
  ok: negative control rejected: test-summary missing lint gate
  ok: negative control rejected: falsy-zero shallow fetch-depth in plan
  ok: negative control rejected: test-summary missing if: always()
  ok: negative control rejected: test-summary PLAN_RESULT gate bypassed
  ok: negative control rejected: test-summary fast arm bypassed
  ok: negative control rejected: test-summary sharded arm bypassed
  ok: negative control rejected: lint job gated by if: condition
[7] Behavioral test of extracted test-summary run: block
  ok: extracted test-summary run: script from .github/workflows/test.yml
  ok: summary matrix (fast pass) -> exit 0
  ok: summary matrix (sharded pass) -> exit 0
  ok: summary matrix (lint fail (fast)) -> exit 1 (rejected)
  ok: summary matrix (plan fail) -> exit 1 (rejected)
  ok: summary matrix (fast skipped) -> exit 1 (rejected)
  ok: summary matrix (sharded skipped) -> exit 1 (rejected)
  ok: summary matrix (empty mode) -> exit 1 (rejected)
test-ci-test-workflow: all 60 passed
Verdict: PASS
```

### 3. Branch-affected suite run (35 suites)

```text
Command: KIT_TEST_LOCK=0 bash tests/run-all.sh --changed origin/master --time
Exit: 0
Output:
run-all: --changed against d627c49d: 6 changed files -> 35 suites (12 named, the rest always-on)
run-all: 35 suites, 4 at a time, 0 serial
run-all: all 35 suites passed, 0 skipped for missing tooling
Verdict: PASS
```

### 4. Local pre-push check (owners, secret scan, tenant leak, features sync, gardener lints, meta)

```text
Command: KIT_TEST_LOCK=0 bash scripts/check.sh
Exit: 0
Output:
owners: 17 paths, all have a row
secret-scan: 2498 tracked files, no secret found
check-no-tenant-leak: PASS (2489 tracked files, 0 leaks)
feature-registry: docs/reference/FEATURES.md is fresh
Passed: 971 / 971
All meta tests passed.
check: all clear
Verdict: PASS
```

## Negative control

Reverting `.github/workflows/test.yml` to `origin/master` removes the `lint` job, `ready_for_review` PR trigger, nightly `schedule`, weight planner `tests/lib/ci-plan.sh`, dynamic `matrix_os` / `fast_shards`, and `lint` summary gate; `tests/test-ci-test-workflow.sh` turns RED and returns GREEN after restore.

```text
Command: bash tests/test-ci-test-workflow.sh
Exit: 1
Output:
  FAIL: live .github/workflows/test.yml failed invariants: missing ready_for_review PR event type; missing schedule trigger; missing nightly cron 0 21 * * *; missing lint job; ... plan job missing ci-plan.sh; missing dynamic matrix_os; missing dynamic fast_shards; test-fast missing --changed + --shard; test-summary needs missing lint/plan/test-fast/test; test-summary does not gate LINT_RESULT;
test-ci-test-workflow: 59 passed, 1 FAILED
Verdict: RED, as expected
```

Broke via `bash scripts/negctl.sh "bash tests/test-ci-test-workflow.sh" "git checkout origin/master -- .github/workflows/test.yml"` (changed: `.github/workflows/test.yml`). Restored with `git checkout`; the tree is clean and the test is green again (`60 passed`, exit 0).

## Rollback

Revert the merge commit on `master` (or restore `.github/workflows/test.yml`, `docs/reference/operations.md`, `docs/team/OWNERS.md`, and `docs/reference/FEATURES.md` to `d627c49d` and remove `tests/lib/ci-plan.sh` and `tests/test-ci-test-workflow.sh`):

```bash
git revert <merge-sha>
```

No external state, secrets, runners, or branch-protection settings are modified by this change.
