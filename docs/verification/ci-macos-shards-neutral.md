# Verification -- ci-macos-shards-neutral

`master` CI in `consolelabs/devkit` failed 5 runs in a row (`50094984419` head `ccbb9d98`, plus `50074698296`, `50071347874`, `50071047458`, `50065621581`) even though `changes`, `lint`, `plan`, and all 5 `ubuntu-latest` shards passed. Inspecting `gh api repos/consolelabs/devkit/actions/runs/50094984419/jobs` (attempts 1 and 2) and the preceding runs showed:
- 1 to 4 hosted `macos-latest` shards were cancelled before runner assignment (`status: "completed"`, `conclusion: "cancelled"`, `runner_id: 0`, `runner_name: ""`, `steps: []`, `labels: ["macos-latest"]`).
- GitHub Actions set `needs.test.result` (`SHARD_RESULT`) to `abandoned`, failing `test (summary)`.

Changes:
1. `tests/lib/ci-plan.sh` and `.github/workflows/test.yml`: keep `ubuntu-latest` at 5 shards (fast lane 1-3) and cut `macos-latest` from 5 shards to 2 shards (fast lane capped at 2), driven by `sharded_matrix` and `fast_matrix` JSON arrays via `strategy.matrix.include`.
2. `tests/lib/ci-summary.sh`: invoked by `test (summary)` with `permissions: actions: read`. Keeps `changes`, `lint`, `plan`, `test-docs`, and every `ubuntu-latest` shard strictly required. When the active lane is `cancelled` or `abandoned` and `macos=run`, queries the GitHub Actions Jobs API (paginated) and treats a `macos-latest` job as neutral only when `conclusion == "cancelled"`, `runner_id` is `null` or `0`, `runner_name` is empty, `steps` is empty (`[]`), and `labels` includes `macos-latest`. Fails closed on any real macOS `failure`, `timed_out`, `skipped`, post-runner `cancelled`, missing/duplicate job, truncated pagination, or API error.

## Shard balance and runtime

- Total suites on `HEAD`: 428 non-runner suites (427 on `origin/master` before adding `tests/test-ci-summary.sh`).
- 1 macOS shard would put all suites (5,436s recorded weight on `origin/master`) into one ~63-73 min job; 2 macOS shards split all 428 suites 50/50 (`2723s` vs `2723s` recorded weight, ~32-38 min estimated wall time per shard vs GitHub Actions' 360 min default job timeout) while cutting concurrent hosted macOS runners from 5 to 2 (60% reduction).

## Green run

```
Command: bash tests/test-ci-summary.sh
Exit: 0
Output:
[1] All-green cases (fast path and forced Jobs API check)
  ok: fast-path SHARD_RESULT=success exits 0 without jobs lookup
  ok: forced Jobs API check with 5 ubuntu + 2 macOS all green exits 0
[2] Neutral macOS no-runner cancel cases
  ok: macOS 2/2 no-runner cancel (runner_id=0, runner_name="", steps=[]) -> neutral PASS
  ok: neutral macOS no-runner cancel appended to GITHUB_STEP_SUMMARY
  ok: macOS 1/2 no-runner cancel (null runner_id/name, SHARD_RESULT=cancelled) -> neutral PASS
  ok: both macOS shards (1/2 and 2/2) no-runner cancelled while all 5 ubuntu pass -> neutral PASS
  ok: test-fast macOS 2/2 no-runner cancel passes when ubuntu fast shards succeed
  ok: replay of run 50094984419 attempt-2 shape passes as neutral
[3] Negative controls: real macOS failures, timeouts, post-runner cancels, and skips MUST FAIL
  ok: negative control: SHARD_RESULT=failure with macOS failure -> FAIL
  ok: negative control: SHARD_RESULT=abandoned with real macOS failure -> FAIL in evaluator
  ok: negative control: mutated 50094984419 shard 5/5 failure -> FAIL
  ... (all 42 checks passed, including HTTP 500 fail-closed and multi-page pagination)
test-ci-summary: all 42 passed
Verdict: PASS
```

```
Command: bash tests/test-ci-test-workflow.sh
Exit: 0
Output:
[8] Planned matrix (5 ubuntu / 2 macOS) and 100% real-repo shard coverage
  ok: push event plans 5 ubuntu shards (1/5..5/5) and 2 macOS shards (1/2..2/2)
  ok: macos=skip PR omits macos-latest from both sharded_matrix and fast_matrix
  ok: fast lane caps macOS at 2 shards while ubuntu scales to 3 shards
  ok: planned macos-latest shards (2) cover 100% of all 428 repo suites with zero overlap
  ok: planned ubuntu-latest shards (5) cover 100% of all 428 repo suites with zero overlap
  ok: macOS 2-shard weight balanced (2723s vs 2723s)
test-ci-test-workflow: all 132 passed
Verdict: PASS
```

```
Command: bash tests/test-run-all-shard.sh
Exit: 0
Output:
test-run-all-shard: all 17 passed
Verdict: PASS
```

```
Command: actionlint -shellcheck shellcheck .github/workflows/test.yml && shellcheck -S warning tests/lib/ci-plan.sh tests/lib/ci-summary.sh tests/test-ci-summary.sh tests/test-ci-test-workflow.sh && /bin/bash -n tests/lib/ci-plan.sh tests/lib/ci-summary.sh tests/test-ci-summary.sh tests/test-ci-test-workflow.sh
Exit: 0
Output:
(no findings)
Verdict: PASS
```

```
Command: bash tests/run-all.sh --changed origin/master --time
Exit: 0
Output:
run-all: --changed against ccbb9d98: 7 changed files -> 32 suites (5 named, the rest always-on)
test-ci-summary                                ok (2s)
test-ci-test-workflow                          ok (15s)
run-all: all 32 suites passed, 0 skipped for missing tooling
Verdict: PASS
```

## Negative control

### 1. Real macOS failure (`conclusion: "failure"`) fails closed even with `SHARD_RESULT=abandoned`

```
Command: CI_SUMMARY_JOBS_FILE="$tmp/macos-fail.json" SHARD_RESULT=abandoned LANE_MODE=sharded MACOS_LANE=run bash tests/lib/ci-summary.sh
Exit: 1
Output:
test (sharded): abandoned
macos: run (push event)
summary: FAIL: test (macos-latest, shard 2/2) failed closed (conclusion=failure, runner_id=302, runner_name="GitHub Actions 302", steps=1, labels=["macos-latest"])
summary: FAIL: unexpected job test (macos-latest, shard 2/2) concluded with failure
Verdict: RED, as expected
```

### 2. Workflow and planner test suite against `origin/master` fails RED

```
Command: git show origin/master:.github/workflows/test.yml > .github/workflows/test.yml && git show origin/master:tests/lib/ci-plan.sh > tests/lib/ci-plan.sh && bash tests/test-ci-test-workflow.sh (then restored)
Exit: 1
Output:
  FAIL: GITHUB_OUTPUT contract failed (rc=0 shards=[1, 2, 3] os=["ubuntu-latest","macos-latest"] sharded_mat= fast_mat=)
  FAIL: live .github/workflows/test.yml failed invariants: missing actions: read; missing dynamic sharded_matrix; missing dynamic fast_matrix; plan does not output sharded_matrix; plan does not output fast_matrix; test job still uses static 5-shard matrix; test-summary missing checkout; test-summary missing SHARDED_MATRIX; test-summary missing FAST_MATRIX; test-summary missing GITHUB_TOKEN; test-summary does not invoke ci-summary.sh;
  FAIL: planned macos-latest shard coverage mismatch (count=0 exp=2 comb=0 uniq=0 total=428)
test-ci-test-workflow: 125 passed, 7 FAILED
Verdict: RED, as expected
```

## Before and after

| | Before | After |
|---|---|---|
| Ubuntu sharded jobs | 5 | 5 |
| macOS sharded jobs | 5 | 2 (50/50 split, 100% of 428 suites) |
| macOS fast shards | 1 to 3 | 1 to 2 |
| macOS no-runner cancel in `test (summary)` | Fails run (`abandoned`) | Neutral PASS with clear log + step summary |
| Real macOS `failure` / post-runner cancel | Fails run | Fails closed (RED negative control verified) |
