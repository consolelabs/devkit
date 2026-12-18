#!/usr/bin/env bash
# test-ci-summary.sh -- unit and negative-control tests for tests/lib/ci-summary.sh.
#
# Verifies:
# - All-green fast/sharded passes
# - macOS no-runner cancelled shard (runner_id null/0, runner_name empty, steps=[]) -> neutral PASS
# - Real macOS failure, timeout, post-runner cancel, wrong labels, or skip -> FAIL (negative controls)
# - Ubuntu failure/cancel/skip (including no-runner cancel), lint/plan/changes failures -> FAIL
# - Missing/duplicate jobs, truncated pagination, API errors, missing credentials -> FAIL
# - Multi-page GitHub Actions Jobs API pagination and HTTP 500 fail-closed behavior
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SUMMARY="$DIR/tests/lib/ci-summary.sh"

PASS=0
FAIL=0
ok() { echo "  ok: $*"; PASS=$((PASS + 1)); }
no() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit-ci-summary-test.XXXXXX")" || exit 1
HTTP_PID=""
cleanup() {
  if [ -n "$HTTP_PID" ]; then
    kill "$HTTP_PID" 2>/dev/null || true
    wait "$HTTP_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT

SHARDED_5_2='[{"os":"ubuntu-latest","shard":1,"shard_total":5},{"os":"ubuntu-latest","shard":2,"shard_total":5},{"os":"ubuntu-latest","shard":3,"shard_total":5},{"os":"ubuntu-latest","shard":4,"shard_total":5},{"os":"ubuntu-latest","shard":5,"shard_total":5},{"os":"macos-build","shard":1,"shard_total":2},{"os":"macos-build","shard":2,"shard_total":2}]'
SHARDED_5_5='[{"os":"ubuntu-latest","shard":1,"shard_total":5},{"os":"ubuntu-latest","shard":2,"shard_total":5},{"os":"ubuntu-latest","shard":3,"shard_total":5},{"os":"ubuntu-latest","shard":4,"shard_total":5},{"os":"ubuntu-latest","shard":5,"shard_total":5},{"os":"macos-build","shard":1,"shard_total":5},{"os":"macos-build","shard":2,"shard_total":5},{"os":"macos-build","shard":3,"shard_total":5},{"os":"macos-build","shard":4,"shard_total":5},{"os":"macos-build","shard":5,"shard_total":5}]'
FAST_2_2='[{"os":"ubuntu-latest","shard":1,"shard_total":2},{"os":"ubuntu-latest","shard":2,"shard_total":2},{"os":"macos-build","shard":1,"shard_total":2},{"os":"macos-build","shard":2,"shard_total":2}]'

# Build a baseline Jobs API payload for 5 ubuntu + 2 macOS (or custom matrix).
# Usage: make_jobs_json <out_file> [jq_transform] [matrix_json] [label]
make_jobs_json() {
  local out_file="$1"
  local transform="${2:-.}"
  local matrix="${3:-$SHARDED_5_2}"
  local label="${4:-shard}"

  jq -n --argjson matrix "$matrix" --arg label "$label" '
    {
      jobs: (
        [
          {id: 101, name: "changes", status: "completed", conclusion: "success", runner_id: 1001, runner_name: "GitHub Actions 1001", labels: ["ubuntu-latest"], steps: [{name: "Set up job"}]},
          {id: 102, name: "lint", status: "completed", conclusion: "success", runner_id: 1002, runner_name: "GitHub Actions 1002", labels: ["ubuntu-latest"], steps: [{name: "Set up job"}]},
          {id: 103, name: "plan", status: "completed", conclusion: "success", runner_id: 1003, runner_name: "GitHub Actions 1003", labels: ["ubuntu-latest"], steps: [{name: "Set up job"}]},
          {id: 104, name: "test (docs-only, always-on lints)", status: "completed", conclusion: "skipped", runner_id: null, runner_name: null, labels: ["ubuntu-latest"], steps: []},
          {id: 105, name: "test (${{ matrix.os }}, fast ${{ matrix.shard }}/${{ needs.plan.outputs.fast_shard_total }})", status: "completed", conclusion: "skipped", runner_id: null, runner_name: null, labels: [], steps: []},
          {id: 999, name: "test (summary)", status: "in_progress", conclusion: null, runner_id: 1099, runner_name: "GitHub Actions 1099", labels: ["ubuntu-latest"], steps: [{name: "Set up job"}]}
        ] + [
          range(0; ($matrix | length)) as $i |
          $matrix[$i] as $m |
          {
            id: (200 + $i),
            name: "test (\($m.os), \($label) \($m.shard)/\($m.shard_total))",
            status: "completed",
            conclusion: "success",
            runner_id: (2000 + $i),
            runner_name: "GitHub Actions \(2000 + $i)",
            labels: (if $m.os == "macos-build" then ["self-hosted", "macos-build"] else [$m.os] end),
            steps: [{name: "Set up job"}, {name: "Complete job"}]
          }
        ]
      )
    }
    | .total_count = (.jobs | length)
  ' | jq "$transform" > "$out_file" || return 1
}

run_case() {
  local label="$1" want_zero="$2" jobs_file="$3" expect_pat="${4:-}"
  shift 4
  local step_sum="$TMP/step-summary.md"
  : > "$step_sum"
  local rc=0 out=""
  local jobs_env=()
  if [ -n "$jobs_file" ]; then
    jobs_env=(CI_SUMMARY_JOBS_FILE="$jobs_file")
  fi
  out="$(
    env \
      CHANGES_RESULT=success \
      DOCS_ONLY=false \
      DOCS_RESULT=skipped \
      PLAN_RESULT=success \
      LINT_RESULT=success \
      LANE_MODE=sharded \
      FAST_RESULT=skipped \
      SHARD_RESULT=abandoned \
      EVENT_NAME=push \
      MATRIX_OS='["ubuntu-latest","macos-build"]' \
      FAST_SHARD_TOTAL=1 \
      SHARDED_MATRIX="$SHARDED_5_2" \
      FAST_MATRIX='[{"os":"ubuntu-latest","shard":1,"shard_total":1},{"os":"macos-build","shard":1,"shard_total":1}]' \
      MACOS_LANE=run \
      MACOS_REASON="push event" \
      GITHUB_STEP_SUMMARY="$step_sum" \
      CI_SUMMARY_API_RETRIES=1 \
      CI_SUMMARY_API_RETRY_DELAY=0 \
      ${jobs_env[@]+"${jobs_env[@]}"} \
      "$@" \
      bash "$SUMMARY" 2>&1
  )" || rc=$?

  if [ "$want_zero" = "0" ]; then
    if [ "$rc" -eq 0 ] && { [ -z "$expect_pat" ] || grep -qF -- "$expect_pat" <<<"$out"; }; then
      ok "$label"
    else
      no "$label (want rc=0 + '$expect_pat'; got rc=$rc out=$out)"
    fi
  else
    if [ "$rc" -ne 0 ] && { [ -z "$expect_pat" ] || grep -qF -- "$expect_pat" <<<"$out"; }; then
      ok "$label"
    else
      no "$label (want non-zero + '$expect_pat'; got rc=$rc out=$out)"
    fi
  fi
}

echo "[1] All-green cases (fast path and forced Jobs API check)"
run_case "fast-path SHARD_RESULT=success exits 0 without jobs lookup" 0 "" \
  "summary: PASS (all jobs succeeded)" \
  SHARD_RESULT=success

J_GREEN="$TMP/green.json"
make_jobs_json "$J_GREEN" "."
run_case "forced Jobs API check with 5 ubuntu + 2 macOS all green exits 0" 0 "$J_GREEN" \
  "summary: PASS (all required jobs verified via jobs API)" \
  SHARD_RESULT=success CI_SUMMARY_FORCE_JOBS_CHECK=1

echo "[2] Neutral macOS no-runner cancel cases"
J_MAC2_NR0="$TMP/mac2-nr0.json"
make_jobs_json "$J_MAC2_NR0" '
  .jobs |= map(if .name == "test (macos-build, shard 2/2)"
    then .conclusion = "cancelled" | .runner_id = 0 | .runner_name = "" | .steps = []
    else . end)
'
run_case "macOS 2/2 no-runner cancel (runner_id=0, runner_name=\"\", steps=[]) -> neutral PASS" 0 "$J_MAC2_NR0" \
  "summary: NEUTRAL macOS no-runner cancel: test (macos-build, shard 2/2)"
if grep -qF "test (macos-build, shard 2/2)" "$TMP/step-summary.md"; then
  ok "neutral macOS no-runner cancel appended to GITHUB_STEP_SUMMARY"
else
  no "expected GITHUB_STEP_SUMMARY to name neutral macOS shard"
fi

J_MAC1_NULL="$TMP/mac1-null.json"
make_jobs_json "$J_MAC1_NULL" '
  .jobs |= map(if .name == "test (macos-build, shard 1/2)"
    then .conclusion = "cancelled" | .runner_id = null | .runner_name = null | .steps = []
    else . end)
'
run_case "macOS 1/2 no-runner cancel (null runner_id/name, SHARD_RESULT=cancelled) -> neutral PASS" 0 "$J_MAC1_NULL" \
  "summary: NEUTRAL macOS no-runner cancel: test (macos-build, shard 1/2)" \
  SHARD_RESULT=cancelled

J_BOTH_MAC="$TMP/mac-both.json"
make_jobs_json "$J_BOTH_MAC" '
  .jobs |= map(if (.name == "test (macos-build, shard 1/2)" or .name == "test (macos-build, shard 2/2)")
    then .conclusion = "cancelled" | .runner_id = 0 | .runner_name = "" | .steps = []
    else . end)
'
run_case "both macOS shards (1/2 and 2/2) no-runner cancelled while all 5 ubuntu pass -> neutral PASS" 0 "$J_BOTH_MAC" \
  "2 macOS shard(s) cancelled before runner assignment treated as neutral"

J_FAST_NR="$TMP/fast-nr.json"
make_jobs_json "$J_FAST_NR" '
  .jobs |= map(if .name == "test (macos-build, fast 2/2)"
    then .conclusion = "cancelled" | .runner_id = 0 | .runner_name = "" | .steps = []
    else . end)
' "$FAST_2_2" "fast"
run_case "test-fast macOS 2/2 no-runner cancel passes when ubuntu fast shards succeed" 0 "$J_FAST_NR" \
  "summary: NEUTRAL macOS no-runner cancel: test (macos-build, fast 2/2)" \
  LANE_MODE=fast FAST_RESULT=abandoned SHARD_RESULT=skipped FAST_MATRIX="$FAST_2_2" FAST_SHARD_TOTAL=2

J_50094984419="$TMP/replay-50094984419.json"
make_jobs_json "$J_50094984419" '
  .jobs |= map(if .name == "test (macos-build, shard 5/5)"
    then .conclusion = "cancelled" | .runner_id = 0 | .runner_name = "" | .runner_group_id = 0 | .runner_group_name = "" | .steps = []
    else . end)
' "$SHARDED_5_5" "shard"
run_case "replay of run 50094984419 attempt-2 shape passes as neutral" 0 "$J_50094984419" \
  "summary: NEUTRAL macOS no-runner cancel: test (macos-build, shard 5/5)" \
  SHARDED_MATRIX="$SHARDED_5_5"

echo "[3] Negative controls: real macOS failures, timeouts, post-runner cancels, and skips MUST FAIL"
J_MAC_FAIL="$TMP/mac-fail.json"
make_jobs_json "$J_MAC_FAIL" '
  .jobs |= map(if .name == "test (macos-build, shard 2/2)"
    then .conclusion = "failure"
    else . end)
'
run_case "negative control: SHARD_RESULT=failure with macOS failure -> FAIL" 1 "$J_MAC_FAIL" \
  "reported failure" \
  SHARD_RESULT=failure

run_case "negative control: SHARD_RESULT=abandoned with real macOS failure -> FAIL in evaluator" 1 "$J_MAC_FAIL" \
  "test (macos-build, shard 2/2) failed closed (conclusion=failure" \
  SHARD_RESULT=abandoned

J_50094984419_FAIL="$TMP/replay-50094984419-fail.json"
make_jobs_json "$J_50094984419_FAIL" '
  .jobs |= map(if .name == "test (macos-build, shard 5/5)"
    then .conclusion = "failure"
    else . end)
' "$SHARDED_5_5" "shard"
run_case "negative control: mutated 50094984419 shard 5/5 failure -> FAIL" 1 "$J_50094984419_FAIL" \
  "test (macos-build, shard 5/5) failed closed (conclusion=failure" \
  SHARDED_MATRIX="$SHARDED_5_5"

J_MAC_TMO="$TMP/mac-tmo.json"
make_jobs_json "$J_MAC_TMO" '
  .jobs |= map(if .name == "test (macos-build, shard 1/2)"
    then .conclusion = "timed_out"
    else . end)
'
run_case "negative control: macOS timed_out -> FAIL" 1 "$J_MAC_TMO" \
  "conclusion=timed_out"

J_MAC_POST="$TMP/mac-post.json"
make_jobs_json "$J_MAC_POST" '
  .jobs |= map(if .name == "test (macos-build, shard 2/2)"
    then .conclusion = "cancelled" | .runner_id = 1000009315 | .runner_name = "GitHub Actions 1000009315" | .steps = [{name: "Set up job"}]
    else . end)
'
run_case "negative control: macOS cancelled AFTER runner assigned -> FAIL" 1 "$J_MAC_POST" \
  "runner_id=1000009315"

J_MAC_RID="$TMP/mac-rid.json"
make_jobs_json "$J_MAC_RID" '
  .jobs |= map(if .name == "test (macos-build, shard 2/2)"
    then .conclusion = "cancelled" | .runner_id = 1000009315 | .runner_name = "" | .steps = []
    else . end)
'
run_case "negative control: macOS cancelled with non-zero runner_id -> FAIL" 1 "$J_MAC_RID" \
  "runner_id=1000009315"

J_MAC_RNAME="$TMP/mac-rname.json"
make_jobs_json "$J_MAC_RNAME" '
  .jobs |= map(if .name == "test (macos-build, shard 2/2)"
    then .conclusion = "cancelled" | .runner_id = 0 | .runner_name = "GitHub Actions 1" | .steps = []
    else . end)
'
run_case "negative control: macOS cancelled with non-empty runner_name -> FAIL" 1 "$J_MAC_RNAME" \
  "runner_name=\"GitHub Actions 1\""

J_MAC_STEPS="$TMP/mac-steps.json"
make_jobs_json "$J_MAC_STEPS" '
  .jobs |= map(if .name == "test (macos-build, shard 2/2)"
    then .conclusion = "cancelled" | .runner_id = 0 | .runner_name = "" | .steps = [{name: "Set up job"}]
    else . end)
'
run_case "negative control: macOS cancelled with non-empty steps -> FAIL" 1 "$J_MAC_STEPS" \
  "steps=1"

J_MAC_LBL_UBU="$TMP/mac-lbl-ubu.json"
make_jobs_json "$J_MAC_LBL_UBU" '
  .jobs |= map(if .name == "test (macos-build, shard 2/2)"
    then .conclusion = "cancelled" | .runner_id = 0 | .runner_name = "" | .steps = [] | .labels = ["ubuntu-latest"]
    else . end)
'
run_case "negative control: macOS cancelled with ubuntu-latest label -> FAIL" 1 "$J_MAC_LBL_UBU" \
  "labels=[\"ubuntu-latest\"]"

J_MAC_LBL_EMPTY="$TMP/mac-lbl-empty.json"
make_jobs_json "$J_MAC_LBL_EMPTY" '
  .jobs |= map(if .name == "test (macos-build, shard 2/2)"
    then .conclusion = "cancelled" | .runner_id = 0 | .runner_name = "" | .steps = [] | .labels = []
    else . end)
'
run_case "negative control: macOS cancelled with empty labels -> FAIL" 1 "$J_MAC_LBL_EMPTY" \
  "labels=[]"

J_MAC_SKIP="$TMP/mac-skip.json"
make_jobs_json "$J_MAC_SKIP" '
  .jobs |= map(if .name == "test (macos-build, shard 2/2)"
    then .conclusion = "skipped" | .runner_id = null | .runner_name = null | .steps = []
    else . end)
'
run_case "negative control: macOS skipped on non-PR -> FAIL" 1 "$J_MAC_SKIP" \
  "conclusion=skipped"

echo "[3b] Fork-PR macOS skip neutrality and same-repo negative controls"
run_case "fork PR with macOS skipped (SHARD_RESULT=abandoned) -> neutral PASS" 0 "$J_MAC_SKIP" \
  "summary: NEUTRAL macOS fork-PR skip: test (macos-build, shard 2/2)" \
  EVENT_NAME=pull_request PR_HEAD_REPO=someone/devkit PR_BASE_REPO=consolelabs/devkit
if grep -qF "NEUTRAL macOS fork-PR skip: test (macos-build, shard 2/2)" "$TMP/step-summary.md"; then
  ok "neutral macOS fork-PR skip appended to GITHUB_STEP_SUMMARY"
else
  no "expected GITHUB_STEP_SUMMARY to name neutral fork-PR macOS skip"
fi

run_case "fork PR with macOS skipped (forced Jobs API check) -> neutral PASS" 0 "$J_MAC_SKIP" \
  "1 macOS shard(s) skipped on fork PR treated as neutral" \
  EVENT_NAME=pull_request PR_HEAD_REPO=someone/devkit PR_BASE_REPO=consolelabs/devkit \
  SHARD_RESULT=success CI_SUMMARY_FORCE_JOBS_CHECK=1

run_case "deleted fork PR (empty PR_HEAD_REPO) with macOS skipped -> neutral PASS" 0 "$J_MAC_SKIP" \
  "summary: NEUTRAL macOS fork-PR skip: test (macos-build, shard 2/2)" \
  EVENT_NAME=pull_request PR_HEAD_REPO="" PR_BASE_REPO=consolelabs/devkit

run_case "negative control: same-repo PR with macOS skipped (SHARD_RESULT=abandoned) -> FAIL" 1 "$J_MAC_SKIP" \
  "conclusion=skipped" \
  EVENT_NAME=pull_request PR_HEAD_REPO=consolelabs/devkit PR_BASE_REPO=consolelabs/devkit

run_case "negative control: same-repo PR with macOS skipped (forced Jobs API check) -> FAIL" 1 "$J_MAC_SKIP" \
  "conclusion=skipped" \
  EVENT_NAME=pull_request PR_HEAD_REPO=consolelabs/devkit PR_BASE_REPO=consolelabs/devkit \
  SHARD_RESULT=success CI_SUMMARY_FORCE_JOBS_CHECK=1

run_case "negative control: PR with missing PR_BASE_REPO and macOS skipped -> FAIL" 1 "$J_MAC_SKIP" \
  "conclusion=skipped" \
  EVENT_NAME=pull_request PR_HEAD_REPO=someone/devkit PR_BASE_REPO=""

J_MAC_FORK_STEPS="$TMP/mac-fork-steps.json"
make_jobs_json "$J_MAC_FORK_STEPS" '
  .jobs |= map(if .name == "test (macos-build, shard 2/2)"
    then .conclusion = "skipped" | .runner_id = 0 | .runner_name = "" | .steps = [{name: "Set up job"}]
    else . end)
'
run_case "negative control: fork PR with macOS skipped and non-empty steps -> FAIL" 1 "$J_MAC_FORK_STEPS" \
  "steps=1" \
  EVENT_NAME=pull_request PR_HEAD_REPO=someone/devkit PR_BASE_REPO=consolelabs/devkit

J_MAC_FORK_RID="$TMP/mac-fork-rid.json"
make_jobs_json "$J_MAC_FORK_RID" '
  .jobs |= map(if .name == "test (macos-build, shard 2/2)"
    then .conclusion = "skipped" | .runner_id = 1001 | .runner_name = "" | .steps = []
    else . end)
'
run_case "negative control: fork PR with macOS skipped and non-zero runner_id -> FAIL" 1 "$J_MAC_FORK_RID" \
  "runner_id=1001" \
  EVENT_NAME=pull_request PR_HEAD_REPO=someone/devkit PR_BASE_REPO=consolelabs/devkit

J_UBU_FORK_SKIP="$TMP/ubu-fork-skip.json"
make_jobs_json "$J_UBU_FORK_SKIP" '
  .jobs |= map(if .name == "test (ubuntu-latest, shard 3/5)"
    then .conclusion = "skipped" | .runner_id = null | .runner_name = null | .steps = []
    else . end)
'
run_case "negative control: fork PR with ubuntu shard skipped -> FAIL" 1 "$J_UBU_FORK_SKIP" \
  "ubuntu required: conclusion=skipped" \
  EVENT_NAME=pull_request PR_HEAD_REPO=someone/devkit PR_BASE_REPO=consolelabs/devkit

run_case "negative control: fork PR with real macOS failure -> FAIL" 1 "$J_MAC_FAIL" \
  "conclusion=failure" \
  EVENT_NAME=pull_request PR_HEAD_REPO=someone/devkit PR_BASE_REPO=consolelabs/devkit

run_case "negative control: same-repo PR claiming fork-PR skip reason -> FAIL" 1 "" \
  "event is not a fork PR" \
  EVENT_NAME=pull_request PR_HEAD_REPO=consolelabs/devkit PR_BASE_REPO=consolelabs/devkit \
  SHARD_RESULT=success MACOS_LANE=skip MACOS_REASON="fork PR (self-hosted macOS skipped)"

echo "[4] Ubuntu, lint, changes, plan, and macos-skip strictness"
J_UBU_FAIL="$TMP/ubu-fail.json"
make_jobs_json "$J_UBU_FAIL" '
  .jobs |= map(if .name == "test (ubuntu-latest, shard 3/5)"
    then .conclusion = "failure"
    else . end)
'
run_case "ubuntu shard failure -> FAIL" 1 "$J_UBU_FAIL" \
  "ubuntu required: conclusion=failure"

J_UBU_NR="$TMP/ubu-nr.json"
make_jobs_json "$J_UBU_NR" '
  .jobs |= map(if .name == "test (ubuntu-latest, shard 3/5)"
    then .conclusion = "cancelled" | .runner_id = 0 | .runner_name = "" | .steps = []
    else . end)
'
run_case "ubuntu shard no-runner cancel -> FAIL (never neutral)" 1 "$J_UBU_NR" \
  "ubuntu required: conclusion=cancelled"

J_UBU_SKIP="$TMP/ubu-skip.json"
make_jobs_json "$J_UBU_SKIP" '
  .jobs |= map(if .name == "test (ubuntu-latest, shard 3/5)"
    then .conclusion = "skipped" | .runner_id = null | .runner_name = null | .steps = []
    else . end)
'
run_case "ubuntu shard skipped -> FAIL" 1 "$J_UBU_SKIP" \
  "ubuntu required: conclusion=skipped"

run_case "lint failure via LINT_RESULT -> FAIL" 1 "$J_GREEN" \
  "lint=failure" \
  LINT_RESULT=failure SHARD_RESULT=success

J_LINT_CANCEL="$TMP/lint-cancel.json"
make_jobs_json "$J_LINT_CANCEL" '
  .jobs |= map(if .name == "lint"
    then .conclusion = "cancelled"
    else . end)
'
run_case "lint cancelled in jobs JSON -> FAIL" 1 "$J_LINT_CANCEL" \
  "job lint conclusion is cancelled, expected success"

J_CHANGES_FAIL="$TMP/changes-fail.json"
make_jobs_json "$J_CHANGES_FAIL" '
  .jobs |= map(if .name == "changes"
    then .conclusion = "failure"
    else . end)
'
run_case "changes failed in jobs JSON -> FAIL" 1 "$J_CHANGES_FAIL" \
  "job changes conclusion is failure, expected success"

J_PLAN_SKIP="$TMP/plan-skip.json"
make_jobs_json "$J_PLAN_SKIP" '
  .jobs |= map(if .name == "plan"
    then .conclusion = "skipped"
    else . end)
'
run_case "plan skipped in jobs JSON -> FAIL" 1 "$J_PLAN_SKIP" \
  "job plan conclusion is skipped, expected success"

run_case "SHARD_RESULT=abandoned when MACOS_LANE=skip -> FAIL" 1 "$J_MAC2_NR0" \
  "ubuntu cancels never pass" \
  MACOS_LANE=skip

echo "[5] Missing/duplicate jobs, truncated pagination, invalid matrix, and missing creds"
J_MISS_UBU="$TMP/miss-ubu.json"
make_jobs_json "$J_MISS_UBU" '
  .jobs |= map(select(.name != "test (ubuntu-latest, shard 5/5)"))
  | .total_count = (.jobs | length)
'
run_case "missing expected ubuntu shard 5/5 -> FAIL" 1 "$J_MISS_UBU" \
  "missing expected matrix job test (ubuntu-latest, shard 5/5)"

J_MISS_MAC="$TMP/miss-mac.json"
make_jobs_json "$J_MISS_MAC" '
  .jobs |= map(select(.name != "test (macos-build, shard 2/2)"))
  | .total_count = (.jobs | length)
'
run_case "missing expected macOS shard 2/2 -> FAIL" 1 "$J_MISS_MAC" \
  "missing expected matrix job test (macos-build, shard 2/2)"

J_DUP_JOB="$TMP/dup-job.json"
make_jobs_json "$J_DUP_JOB" '
  .jobs += [.jobs[] | select(.name == "test (macos-build, shard 1/2)")]
  | .total_count = (.jobs | length)
'
run_case "duplicate job entry for expected shard -> FAIL" 1 "$J_DUP_JOB" \
  "duplicate job entries for test (macos-build, shard 1/2)"

J_TRUNC="$TMP/trunc.json"
make_jobs_json "$J_TRUNC" '.total_count = ((.jobs | length) + 5)'
run_case "truncated jobs payload (total_count > jobs length) -> FAIL" 1 "$J_TRUNC" \
  "jobs list truncated"

J_EXTRA_FAIL="$TMP/extra-fail.json"
make_jobs_json "$J_EXTRA_FAIL" '
  .jobs += [{id: 901, name: "side-job", status: "completed", conclusion: "failure", labels: ["ubuntu-latest"], steps: []}]
  | .total_count = (.jobs | length)
'
run_case "unexpected extra failed job in run -> FAIL" 1 "$J_EXTRA_FAIL" \
  "unexpected job side-job concluded with failure"

J_EXTRA_MAT="$TMP/extra-mat.json"
make_jobs_json "$J_EXTRA_MAT" '
  .jobs += [{id: 902, name: "test (macos-build, shard 3/5)", status: "completed", conclusion: "success", runner_id: 2099, runner_name: "GitHub Actions 2099", labels: ["self-hosted", "macos-build"], steps: [{name: "Set up job"}]}]
  | .total_count = (.jobs | length)
'
run_case "unexpected matrix job outside planned matrix -> FAIL" 1 "$J_EXTRA_MAT" \
  "unexpected matrix job test (macos-build, shard 3/5) outside planned matrix"

J_INPROG="$TMP/inprog.json"
make_jobs_json "$J_INPROG" '
  .jobs |= map(if .name == "test (macos-build, shard 2/2)"
    then .status = "in_progress" | .conclusion = null
    else . end)
'
run_case "incomplete job status=in_progress -> FAIL" 1 "$J_INPROG" \
  "status is in_progress, expected completed"

run_case "unreadable CI_SUMMARY_JOBS_FILE -> FAIL" 1 "$TMP/does-not-exist.json" \
  "jobs file missing or unreadable"

printf '{not-json\n' > "$TMP/corrupt.json"
run_case "corrupt JSON jobs file -> FAIL" 1 "$TMP/corrupt.json" \
  "jobs JSON evaluation failed"

run_case "invalid empty SHARDED_MATRIX -> FAIL" 1 "$J_GREEN" \
  "invalid or missing active matrix JSON" \
  SHARDED_MATRIX="[]"

run_case "missing GITHUB_TOKEN in API mode -> FAIL" 1 "" \
  "GITHUB_TOKEN is required" \
  GITHUB_REPOSITORY="consolelabs/devkit" GITHUB_RUN_ID="50094984419" GITHUB_TOKEN=""

run_case "missing GITHUB_RUN_ID in API mode -> FAIL" 1 "" \
  "GITHUB_RUN_ID missing or invalid" \
  GITHUB_REPOSITORY="consolelabs/devkit" GITHUB_RUN_ID="" GITHUB_TOKEN="tok"

echo "[6] Live HTTP API error and multi-page pagination tests"
# wait_for_port <port-file> <server-pid> <max-tenths-of-a-second>: print the port once the server
# wrote it. The server binds port 0, so a busy port is not the risk; the risk is a slow python
# start on a loaded runner, which a fixed 4 s wait lost. Fails at once when the server died.
wait_for_port() {
  local pf="$1" pid="$2" max="$3" i=0
  while [ "$i" -lt "$max" ]; do
    if [ -s "$pf" ]; then cat "$pf"; return 0; fi
    if ! kill -0 "$pid" 2>/dev/null; then
      [ -s "$pf" ] && { cat "$pf"; return 0; }
      return 1
    fi
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}
WFP="$TMP/wfp"; mkdir -p "$WFP"
( sleep 1.5; echo 4242 > "$WFP/slow.port" ) & slow_pid=$!
got="$(wait_for_port "$WFP/slow.port" "$slow_pid" 40)"
[ "$got" = "4242" ] && ok "wait_for_port: a server that needs 1.5 s to start is found" || no "wait_for_port missed a slow start (got [$got])"
wait "$slow_pid" 2>/dev/null
( exit 1 ) & dead_pid=$!; wait "$dead_pid" 2>/dev/null
t0=$SECONDS
wait_for_port "$WFP/dead.port" "$dead_pid" 300 >/dev/null; dead_rc=$?
[ "$dead_rc" -ne 0 ] && [ $((SECONDS - t0)) -lt 3 ] && ok "wait_for_port: a server that died fails at once, not after the full wait" || no "wait_for_port on a dead server: rc=$dead_rc after $((SECONDS - t0)) s"
# negative control: with the cap too short for the start time (the old 4 s wait on a slow runner) the port is missed
( sleep 2; echo 4343 > "$WFP/late.port" ) & late_pid=$!
wait_for_port "$WFP/late.port" "$late_pid" 10 >/dev/null; late_rc=$?
[ "$late_rc" -ne 0 ] && ok "negative control: a wait shorter than the start time misses the port" || no "negative control: a 1 s wait still found a 2 s server"
wait "$late_pid" 2>/dev/null
if command -v python3 >/dev/null 2>&1; then
  J_ALL_PAG="$TMP/all-pag.json"
  make_jobs_json "$J_ALL_PAG" '
    .jobs |= map(if .name == "test (macos-build, shard 2/2)"
      then .conclusion = "cancelled" | .runner_id = 0 | .runner_name = "" | .steps = []
      else . end)
  '
  jq '{total_count: .total_count, jobs: .jobs[:6]}' "$J_ALL_PAG" > "$TMP/page1.json"
  jq '{total_count: .total_count, jobs: .jobs[6:]}' "$J_ALL_PAG" > "$TMP/page2.json"

  cat > "$TMP/mock_api.py" <<'PY'
import http.server
import json
import sys
import urllib.parse

port_file, p1_file, p2_file, log_file = sys.argv[1:5]
with open(p1_file, "r", encoding="utf-8") as f:
    PAGE1 = f.read()
with open(p2_file, "r", encoding="utf-8") as f:
    PAGE2 = f.read()

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        qs = urllib.parse.parse_qs(parsed.query)
        auth = self.headers.get("Authorization", "")
        with open(log_file, "a", encoding="utf-8") as lf:
            lf.write(f"{parsed.path}?{parsed.query}|auth={auth}\n")
        if parsed.path.startswith("/fail/"):
            self.send_response(500)
            self.end_headers()
            self.wfile.write(b'{"message":"server error"}')
            return
        if parsed.path == "/repos/consolelabs/devkit/actions/runs/50094984419/attempts/2/jobs":
            if auth != "Bearer test-token-123":
                self.send_response(401)
                self.end_headers()
                return
            page = qs.get("page", ["1"])[0]
            body = PAGE1 if page == "1" else (PAGE2 if page == "2" else json.dumps({"total_count": 13, "jobs": []}))
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(body.encode("utf-8"))
            return
        self.send_response(404)
        self.end_headers()

    def log_message(self, fmt, *args):
        return

srv = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w", encoding="utf-8") as pf:
    pf.write(str(srv.server_address[1]))
srv.serve_forever()
PY
  PORT_FILE="$TMP/http.port"
  HTTP_LOG="$TMP/http.log"
  : > "$HTTP_LOG"
  python3 "$TMP/mock_api.py" "$PORT_FILE" "$TMP/page1.json" "$TMP/page2.json" "$HTTP_LOG" &
  HTTP_PID=$!

  port="$(wait_for_port "$PORT_FILE" "$HTTP_PID" 300)" || port=""

  if [ -n "$port" ]; then
    run_case "HTTP 500 from Jobs API fails closed" 1 "" \
      "GitHub jobs API request failed" \
      GITHUB_API_URL="http://127.0.0.1:${port}/fail" \
      GITHUB_REPOSITORY="consolelabs/devkit" \
      GITHUB_RUN_ID="50094984419" \
      GITHUB_RUN_ATTEMPT="2" \
      GITHUB_TOKEN="test-token-123"

    run_case "multi-page Jobs API response (page=1 + page=2) passes neutral macOS cancel" 0 "" \
      "summary: NEUTRAL macOS no-runner cancel: test (macos-build, shard 2/2)" \
      GITHUB_API_URL="http://127.0.0.1:${port}" \
      GITHUB_REPOSITORY="consolelabs/devkit" \
      GITHUB_RUN_ID="50094984419" \
      GITHUB_RUN_ATTEMPT="2" \
      GITHUB_TOKEN="test-token-123"

    if grep -qF "/repos/consolelabs/devkit/actions/runs/50094984419/attempts/2/jobs?per_page=100&page=1|auth=Bearer test-token-123" "$HTTP_LOG" \
      && grep -qF "/repos/consolelabs/devkit/actions/runs/50094984419/attempts/2/jobs?per_page=100&page=2|auth=Bearer test-token-123" "$HTTP_LOG"; then
      ok "API pagination queried attempt 2 pages 1 and 2 with Bearer auth header"
    else
      no "unexpected HTTP log: $(cat "$HTTP_LOG")"
    fi
  else
    no "mock HTTP server failed to bind port"
  fi
else
  echo "  SKIP: python3 unavailable for mock HTTP server test"
fi

echo ""
if [ "$FAIL" -gt 0 ]; then
  echo "test-ci-summary: $PASS passed, $FAIL FAILED" >&2
  exit 1
fi
echo "test-ci-summary: all $PASS passed"
