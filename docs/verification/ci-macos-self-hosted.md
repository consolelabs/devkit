# Verification -- ci-macos-self-hosted

Headless CI configuration change (no visible UI surface).

Switches `consolelabs/devkit` macOS CI from GitHub-hosted `macos-latest` (3 cores) to the Mini self-hosted macOS VM runner pool (`["self-hosted","macos-build"]`, 6 vCPUs) with fail-closed fork PR isolation across `.github/workflows/test.yml`, `tests/lib/ci-plan.sh`, `tests/lib/ci-summary.sh`, `tests/test-ci-test-workflow.sh`, `tests/test-ci-summary.sh`, and `docs/reference/operations.md`. `MACOS_PATHS` in `tests/lib/ci-plan.sh` is left untouched (open PR #1342 edits it), and `RUN_ALL_TIMEOUT_FLOOR_SECS: 300` is retained as a safety margin under concurrent Mini VM load.

## Green run

```
Command: bash tests/test-ci-summary.sh
Exit: 0
Output:
[1] All-green cases (fast path and forced Jobs API check)
  ok: fast-path SHARD_RESULT=success exits 0 without jobs lookup
  ok: forced Jobs API check with 5 ubuntu + 2 macOS all green exits 0
[3b] Fork-PR macOS skip neutrality and same-repo negative controls
  ok: fork PR with macOS skipped (SHARD_RESULT=abandoned) -> neutral PASS
  ok: neutral macOS fork-PR skip appended to GITHUB_STEP_SUMMARY
  ok: fork PR with macOS skipped (forced Jobs API check) -> neutral PASS
  ok: deleted fork PR (empty PR_HEAD_REPO) with macOS skipped -> neutral PASS
  ok: negative control: same-repo PR with macOS skipped (SHARD_RESULT=abandoned) -> FAIL
  ok: negative control: same-repo PR with macOS skipped (forced Jobs API check) -> FAIL
  ok: negative control: same-repo PR claiming fork-PR skip reason -> FAIL
test-ci-summary: all 57 passed
Verdict: PASS
```

```
Command: bash tests/test-ci-test-workflow.sh
Exit: 0
Output:
[3] macOS lane: off the PR lane unless labelled or a macOS-sensitive path changes
  ok: PR touching bin/ runs ubuntu-latest and macos-build
  ok: negative control: fork PR touching bin/ with macos label skips self-hosted macOS
  ok: negative control: fork PR fixture emits zero macos-build jobs in both sharded_matrix and fast_matrix
[6] Workflow YAML invariants and negative controls
  ok: live .github/workflows/test.yml passes all YAML and security invariants
  ok: actionlint + shellcheck pass on .github/workflows/test.yml
[8] Planned matrix (5 ubuntu / 2 macOS) and 100% real-repo shard coverage
  ok: push event plans 5 ubuntu shards (1/5..5/5) and 2 macOS shards (1/2..2/2)
  ok: planned macos-build shards (2) cover 100% of all 429 repo suites with zero overlap
  ok: planned ubuntu-latest shards (5) cover 100% of all 429 repo suites with zero overlap
  ok: macOS 2-shard weight balanced (2728s vs 2728s)
test-ci-test-workflow: all 149 passed
Verdict: PASS
```

```
Command: bash bin/test-affected --base origin/master
Exit: 0
Output:
repin: all pins fresh in hooks/codex-hooks.json
test-affected: 5 to run, 2 at a time (halved: host load is over the load-warn threshold)
.....
PASS tests/test-ci-summary.sh
PASS tests/test-ci-test-workflow.sh
PASS tests/test-meta-docs-registry.sh
PASS tests/test-meta-plugin-hooks.sh
PASS tests/test-meta-vmodel-dispatch.sh
test-affected: 5 selected, 5 pass, 0 cached, 0 fail, 0 timeout, 0 uncovered
Verdict: PASS
```

```
Command: KIT_HOST_STATE_GUARD=off bash tests/run-all.sh --changed origin/master --no-cache --time
Exit: 0
Output:
run-all: --changed against 8331f2f3: 6 changed files -> 32 suites (5 named, the rest always-on)
test-ci-summary                                ok (7s)
test-ci-test-workflow                          ok (25s)
run-all: all 32 suites passed, 0 skipped for missing tooling
Verdict: PASS
```

```
Command: actionlint -shellcheck shellcheck .github/workflows/test.yml && shellcheck --norc -S warning tests/lib/ci-plan.sh tests/lib/ci-summary.sh tests/test-ci-test-workflow.sh tests/test-ci-summary.sh && /bin/bash -n tests/lib/ci-plan.sh tests/lib/ci-summary.sh tests/test-ci-test-workflow.sh tests/test-ci-summary.sh && bash lib/codex/repin.sh check
Exit: 0
Output:
repin: all pins fresh in hooks/codex-hooks.json
Verdict: PASS
```

## Negative control

### 1. Fork PR fixture touching `bin/` with `macos` label never schedules `macos-build`

```
Command: CI_PLAN_REPO_ROOT="$tmp/r" EVENT_NAME=pull_request BASE_SHA="$b" PR_DRAFT=false PR_MACOS_LABEL=true PR_HEAD_REPO=forkuser/devkit PR_BASE_REPO=consolelabs/devkit bash tests/lib/ci-plan.sh
Exit: 0
Output:
matrix_os=["ubuntu-latest"]
sharded_matrix=[{"os":"ubuntu-latest","shard":1,"shard_total":5},{"os":"ubuntu-latest","shard":2,"shard_total":5},{"os":"ubuntu-latest","shard":3,"shard_total":5},{"os":"ubuntu-latest","shard":4,"shard_total":5},{"os":"ubuntu-latest","shard":5,"shard_total":5}]
fast_matrix=[{"os":"ubuntu-latest","shard":1,"shard_total":1}]
macos=skip
macos_reason=fork PR (self-hosted macOS skipped)
Verdict: PASS (fork guard excludes macos-build)
```

### 2. Same-repo PR with a skipped `macos-build` job fails `test (summary)`

```
Command: EVENT_NAME=pull_request PR_HEAD_REPO=consolelabs/devkit PR_BASE_REPO=consolelabs/devkit MACOS_LANE=run CI_SUMMARY_JOBS_FILE="$tmp/same-repo-skip.json" CI_SUMMARY_FORCE_JOBS_CHECK=1 bash tests/lib/ci-summary.sh
Exit: 1
Output:
macos: run (PR has the macos label)
summary: FAIL: test (macos-build, fast 1/1) failed closed (conclusion=skipped, runner_id=null, runner_name="", steps=0, labels=[])
Verdict: RED, as expected
```

### 3. Reverting `.github/workflows/test.yml`, `tests/lib/ci-plan.sh`, and `tests/lib/ci-summary.sh` to `origin/master` fails `tests/test-ci-test-workflow.sh`

```
Command: git show origin/master:.github/workflows/test.yml > "$tmp/repo/.github/workflows/test.yml" && git show origin/master:tests/lib/ci-plan.sh > "$tmp/repo/tests/lib/ci-plan.sh" && git show origin/master:tests/lib/ci-summary.sh > "$tmp/repo/tests/lib/ci-summary.sh" && bash "$tmp/repo/tests/test-ci-test-workflow.sh"
Exit: 1
Output:
  FAIL: PR touching bin/ runs ubuntu-latest and macos-build (missing: matrix_os=["ubuntu-latest","macos-build"]; got: ... matrix_os=["ubuntu-latest","macos-latest"] ...)
  FAIL: negative control: fork PR touching bin/ with macos label skips self-hosted macOS (...)
  FAIL: live .github/workflows/test.yml failed invariants: test-summary missing EVENT_NAME; test-summary missing PR_HEAD_REPO; test-summary missing PR_BASE_REPO; plan missing PR_HEAD_REPO; plan missing PR_BASE_REPO; workflow still references macos-latest; ...
test-ci-test-workflow: 127 passed, 22 FAILED
Verdict: RED, as expected
```
