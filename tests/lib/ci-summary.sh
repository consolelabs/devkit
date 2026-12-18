#!/usr/bin/env bash
# ci-summary.sh -- evaluate GitHub Actions test (summary) gate.
#
# Preserves strict pass requirements for changes, lint, plan, test-docs, and every
# ubuntu-latest shard, while treating a macos-build shard cancelled before runner
# assignment (conclusion=cancelled, runner_id null/0, runner_name empty, steps=[])
# as neutral via the GitHub Actions Jobs API, and treating a skipped macos-build
# shard as neutral only for fork PRs (never same-repo PRs or non-PR events).
#
# Fails closed on: real macOS failures/timeouts, macOS cancels after runner assignment,
# same-repo or non-PR macOS skips, any ubuntu failure/cancel/skip, any
# lint/changes/plan/docs failure, API errors, truncated pagination, or
# missing/duplicate expected jobs.
set -uo pipefail

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kit-ci-summary.XXXXXX")" || exit 1
trap 'rm -rf "$TMP_DIR"' EXIT

CHANGES_RESULT="${CHANGES_RESULT:-}"
DOCS_ONLY="${DOCS_ONLY:-}"
PLAN_RESULT="${PLAN_RESULT:-}"
LINT_RESULT="${LINT_RESULT:-}"
LANE_MODE="${LANE_MODE:-}"
DOCS_RESULT="${DOCS_RESULT:-}"
FAST_RESULT="${FAST_RESULT:-}"
SHARD_RESULT="${SHARD_RESULT:-}"
MATRIX_OS="${MATRIX_OS:-}"
FAST_SHARD_TOTAL="${FAST_SHARD_TOTAL:-}"
SHARDED_MATRIX="${SHARDED_MATRIX:-}"
FAST_MATRIX="${FAST_MATRIX:-}"
MACOS_LANE="${MACOS_LANE:-}"
MACOS_REASON="${MACOS_REASON:-}"
EVENT_NAME="${EVENT_NAME:-}"
PR_HEAD_REPO="${PR_HEAD_REPO:-}"
PR_BASE_REPO="${PR_BASE_REPO:-}"
IS_FORK_PR=false
if [ "$EVENT_NAME" = "pull_request" ] \
  && [ -n "$PR_BASE_REPO" ] \
  && [ "$PR_HEAD_REPO" != "$PR_BASE_REPO" ]; then
  IS_FORK_PR=true
fi

echo "changes: ${CHANGES_RESULT:-none} (docs_only=${DOCS_ONLY:-none})"
echo "plan: ${PLAN_RESULT:-none} (mode=${LANE_MODE:-none}, os=${MATRIX_OS:-none}, fast_shards=${FAST_SHARD_TOTAL:-none})"
echo "lint: ${LINT_RESULT:-none}"
echo "test-docs: ${DOCS_RESULT:-none}"
echo "test-fast: ${FAST_RESULT:-none}"
echo "test (sharded): ${SHARD_RESULT:-none}"
echo "macos: ${MACOS_LANE:-none} (${MACOS_REASON:-no plan})"

if [ "$MACOS_LANE" = "skip" ] && [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "macOS skipped on purpose: ${MACOS_REASON:-unknown}. It runs on master push and nightly." >> "$GITHUB_STEP_SUMMARY"
fi

if [ "$MACOS_LANE" = "skip" ]; then
  case "$MACOS_REASON" in
    "fork PR"*)
      if [ "$IS_FORK_PR" != "true" ]; then
        echo "summary: FAIL (macos skipped as fork PR, but event is not a fork PR: event=${EVENT_NAME:-empty}, head=${PR_HEAD_REPO:-empty}, base=${PR_BASE_REPO:-empty})" >&2
        exit 1
      fi
      ;;
  esac
fi

if [ "$CHANGES_RESULT" != "success" ]; then
  echo "summary: FAIL (changes=${CHANGES_RESULT:-empty})" >&2
  exit 1
fi

if [ "$LINT_RESULT" != "success" ]; then
  echo "summary: FAIL (lint=${LINT_RESULT:-empty})" >&2
  exit 1
fi

if [ "$DOCS_ONLY" = "true" ]; then
  if [ "$DOCS_RESULT" = "success" ] \
    && [ "$PLAN_RESULT" = "skipped" ] \
    && [ "$FAST_RESULT" = "skipped" ] \
    && [ "$SHARD_RESULT" = "skipped" ]; then
    echo "summary: PASS (docs-only lane passed)"
    exit 0
  fi
  echo "summary: FAIL (docs_only=true invalid state: test-docs=${DOCS_RESULT:-empty}, plan=${PLAN_RESULT:-empty}, test-fast=${FAST_RESULT:-empty}, test=${SHARD_RESULT:-empty})" >&2
  exit 1
fi

if [ "$PLAN_RESULT" != "success" ]; then
  echo "summary: FAIL (plan=${PLAN_RESULT:-empty})" >&2
  exit 1
fi

case "$LANE_MODE" in
  fast)
    active_label="fast"
    active_result="$FAST_RESULT"
    active_matrix="$FAST_MATRIX"
    ;;
  sharded)
    active_label="shard"
    active_result="$SHARD_RESULT"
    active_matrix="$SHARDED_MATRIX"
    ;;
  *)
    echo "unexpected lane mode: ${LANE_MODE:-empty}" >&2
    exit 1
    ;;
esac

if [ "$active_result" = "success" ] && [ "${CI_SUMMARY_FORCE_JOBS_CHECK:-0}" != "1" ]; then
  echo "summary: PASS (all jobs succeeded)"
  exit 0
fi

if [ "$active_result" = "failure" ]; then
  echo "summary: FAIL (active ${LANE_MODE} lane reported failure)" >&2
  exit 1
fi

if [ "$active_result" != "cancelled" ] && [ "$active_result" != "abandoned" ] \
  && ! { [ "$active_result" = "success" ] && [ "${CI_SUMMARY_FORCE_JOBS_CHECK:-0}" = "1" ]; }; then
  echo "summary: FAIL (active ${LANE_MODE} lane result=${active_result:-empty})" >&2
  exit 1
fi

if [ "$active_result" != "success" ] && [ "$MACOS_LANE" != "run" ]; then
  echo "summary: FAIL (active ${LANE_MODE} lane is ${active_result} with macos=${MACOS_LANE:-empty}; ubuntu cancels never pass)" >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "summary: FAIL (jq is required to inspect GitHub Actions jobs)" >&2
  exit 1
fi

if [ -z "$active_matrix" ] || ! jq -e '
  type == "array"
  and length > 0
  and all(.[]; type == "object"
    and (.os == "ubuntu-latest" or .os == "macos-build")
    and ((.shard | type) == "number" and (.shard | floor) == .shard and .shard >= 1)
    and ((.shard_total | type) == "number" and (.shard_total | floor) == .shard_total and .shard_total >= 1))
  and any(.[]; .os == "ubuntu-latest")
' >/dev/null 2>&1 <<<"$active_matrix"; then
  echo "summary: FAIL (invalid or missing active matrix JSON for ${LANE_MODE} lane)" >&2
  exit 1
fi

fetch_jobs_json() {
  local out_file="$1"
  if [ -n "${CI_SUMMARY_JOBS_FILE:-}" ]; then
    if [ ! -r "$CI_SUMMARY_JOBS_FILE" ]; then
      echo "summary: FAIL (jobs file missing or unreadable: $CI_SUMMARY_JOBS_FILE)" >&2
      return 2
    fi
    if ! cp "$CI_SUMMARY_JOBS_FILE" "$out_file" 2>/dev/null; then
      echo "summary: FAIL (failed to read jobs file: $CI_SUMMARY_JOBS_FILE)" >&2
      return 2
    fi
    return 0
  fi

  local repo="${GITHUB_REPOSITORY:-}" run_id="${GITHUB_RUN_ID:-}" token="${GITHUB_TOKEN:-}"
  local attempt="${GITHUB_RUN_ATTEMPT:-}" api_base="${GITHUB_API_URL:-https://api.github.com}"
  api_base="${api_base%/}"

  if [ -z "$repo" ]; then
    echo "summary: FAIL (GITHUB_REPOSITORY is required for jobs API lookup)" >&2
    return 2
  fi
  case "$run_id" in
    ''|*[!0-9]*|0*)
      echo "summary: FAIL (GITHUB_RUN_ID missing or invalid: ${run_id:-empty})" >&2
      return 2
      ;;
  esac
  if [ -z "$token" ]; then
    echo "summary: FAIL (GITHUB_TOKEN is required for jobs API lookup)" >&2
    return 2
  fi
  if ! command -v curl >/dev/null 2>&1; then
    echo "summary: FAIL (curl is required for jobs API lookup)" >&2
    return 2
  fi

  local endpoint
  case "$attempt" in
    ''|*[!0-9]*|0*)
      endpoint="${api_base}/repos/${repo}/actions/runs/${run_id}/jobs"
      ;;
    *)
      endpoint="${api_base}/repos/${repo}/actions/runs/${run_id}/attempts/${attempt}/jobs"
      ;;
  esac

  local cfg="$TMP_DIR/curl-auth.cfg"
  (
    umask 077
    printf 'header = "Authorization: Bearer %s"\n' "$token" > "$cfg"
  ) || return 1

  rm -f "$TMP_DIR"/page_*.json
  local page=1 max_pages=10 accumulated=0 total_count=-1
  while [ "$page" -le "$max_pages" ]; do
    local pfile="$TMP_DIR/page_${page}.json"
    if ! curl -fsSL --connect-timeout 10 --max-time 30 \
      -K "$cfg" \
      -H "Accept: application/vnd.github+json" \
      -H "X-GitHub-Api-Version: 2022-11-28" \
      "${endpoint}?per_page=100&page=${page}" -o "$pfile" 2>"$TMP_DIR/curl.err"; then
      echo "summary: FAIL (GitHub jobs API request failed on page ${page}: $(tr '\n' ' ' < "$TMP_DIR/curl.err"))" >&2
      return 1
    fi
    local page_meta
    if ! page_meta="$(jq -er 'select(type == "object" and (.total_count | type) == "number" and (.jobs | type) == "array") | "\(.total_count) \(.jobs | length)"' "$pfile" 2>/dev/null)"; then
      echo "summary: FAIL (GitHub jobs API returned unexpected JSON on page ${page})" >&2
      return 1
    fi
    local p_total p_len
    p_total="${page_meta%% *}"
    p_len="${page_meta#* }"
    [ "$total_count" -ge 0 ] || total_count="$p_total"
    accumulated=$((accumulated + p_len))
    if [ "$p_len" -eq 0 ] || [ "$accumulated" -ge "$total_count" ]; then
      break
    fi
    page=$((page + 1))
  done

  if [ ! -f "$TMP_DIR/page_1.json" ]; then
    echo "summary: FAIL (no pages retrieved from GitHub jobs API)" >&2
    return 1
  fi
  if ! jq -s '{total_count: .[0].total_count, jobs: [.[].jobs[]]}' "$TMP_DIR"/page_*.json > "$out_file" 2>/dev/null; then
    echo "summary: FAIL (failed to assemble GitHub jobs API pages)" >&2
    return 1
  fi
  return 0
}

cat > "$TMP_DIR/eval.jq" <<'EOF'
if (type != "object") or ((.total_count | type) != "number") or ((.jobs | type) != "array") then
  {ok: false, retryable: false, neutral_macos: [], neutral_fork: [], errors: ["jobs payload missing numeric total_count or jobs array"]}
elif (.jobs | length) < .total_count then
  {ok: false, retryable: false, neutral_macos: [], neutral_fork: [], errors: ["jobs list truncated: got \(.jobs | length) of \(.total_count) total_count"]}
else
  .jobs as $jobs
  | ($matrix | map("test (\(.os), \($label) \(.shard)/\(.shard_total))")) as $expected_names
  | (
      reduce (["changes", "lint", "plan"][]) as $core ([];
        ($jobs | map(select(.name == $core))) as $hits
        | if ($hits | length) == 0 then . + [{retryable: false, msg: "missing required job \($core)"}]
          elif ($hits | length) > 1 then . + [{retryable: false, msg: "duplicate job entries for \($core) (\($hits | length))"}]
          elif ($hits[0].status != "completed") then . + [{retryable: true, msg: "job \($core) status is \($hits[0].status // "null"), expected completed"}]
          elif ($hits[0].conclusion != "success") then . + [{retryable: false, msg: "job \($core) conclusion is \($hits[0].conclusion // "null"), expected success"}]
          else .
          end
      )
    ) as $core_errs
  | (
      reduce $matrix[] as $m ({errs: [], neutral: [], neutral_fork: []};
        ("test (\($m.os), \($label) \($m.shard)/\($m.shard_total))") as $jname
        | ($jobs | map(select(.name == $jname))) as $hits
        | if ($hits | length) == 0 then
            .errs += [{retryable: false, msg: "missing expected matrix job \($jname)"}]
          elif ($hits | length) > 1 then
            .errs += [{retryable: false, msg: "duplicate job entries for \($jname) (\($hits | length))"}]
          else
            $hits[0] as $j
            | (if ($j.steps == null) then [] elif ($j.steps | type) == "array" then $j.steps else null end) as $steps
            | (if ($j.labels == null) then [] elif ($j.labels | type) == "array" then $j.labels else null end) as $labels
            | (if ($steps == null) then -1 else ($steps | length) end) as $step_count
            | if ($j.status != "completed") then
                .errs += [{retryable: true, msg: "\($jname) status is \($j.status // "null"), expected completed"}]
              elif $m.os == "ubuntu-latest" then
                if ($j.conclusion == "success") then .
                else
                  .errs += [{retryable: false, msg: "\($jname) failed closed (ubuntu required: conclusion=\($j.conclusion // "null"), runner_id=\($j.runner_id // "null"))"}]
                end
              elif $m.os == "macos-build" then
                if ($j.conclusion == "success") then .
                elif ($is_fork_pr == true)
                  and ($j.conclusion == "skipped")
                  and ($j.runner_id == null or $j.runner_id == 0)
                  and ($j.runner_name == null or $j.runner_name == "")
                  and ($steps != null and ($steps | length) == 0)
                then
                  .neutral_fork += [{
                    name: $jname,
                    id: ($j.id // "unknown"),
                    conclusion: $j.conclusion
                  }]
                elif ($j.conclusion == "cancelled")
                  and ($j.runner_id == null or $j.runner_id == 0)
                  and ($j.runner_name == null or $j.runner_name == "")
                  and ($steps != null and ($steps | length) == 0)
                  and ($labels != null and ($labels | index("macos-build") != null))
                then
                  .neutral += [{
                    name: $jname,
                    id: ($j.id // "unknown"),
                    conclusion: $j.conclusion,
                    runner_id: $j.runner_id,
                    runner_name: ($j.runner_name // ""),
                    steps: ($steps | length)
                  }]
                else
                  .errs += [{retryable: false, msg: "\($jname) failed closed (conclusion=\($j.conclusion // "null"), runner_id=\($j.runner_id // "null"), runner_name=\(($j.runner_name // "") | @json), steps=\($step_count), labels=\($labels | @json))"}]
                end
              else
                .errs += [{retryable: false, msg: "\($jname) has unexpected os \($m.os)"}]
              end
          end
      )
    ) as $mat_res
  | (
      reduce ($jobs[] | select((.name // "") != "test (summary)")) as $j ([];
        if (($j.conclusion // "") == "failure" or ($j.conclusion // "") == "timed_out") then
          . + [{retryable: false, msg: "unexpected job \($j.name // "unknown") concluded with \($j.conclusion)"}]
        elif (($j.name // "") | test("^test \\((ubuntu-latest|macos-build), ")) and (($expected_names | index($j.name)) == null) then
          . + [{retryable: false, msg: "unexpected matrix job \($j.name) outside planned matrix"}]
        else .
        end
      )
    ) as $extra_errs
  | ($core_errs + $mat_res.errs + $extra_errs) as $all_errs
  | {
      ok: (($all_errs | length) == 0),
      retryable: (any($all_errs[]; .retryable == true) and all($all_errs[]; .retryable == true)),
      neutral_macos: $mat_res.neutral,
      neutral_fork: $mat_res.neutral_fork,
      errors: ($all_errs | map(.msg) | unique)
    }
end
EOF

retries="${CI_SUMMARY_API_RETRIES:-3}"
retry_delay="${CI_SUMMARY_API_RETRY_DELAY:-2}"
case "$retries" in ''|*[!0-9]*|0*) retries=3 ;; esac
case "$retry_delay" in ''|*[!0-9]*) retry_delay=2 ;; esac
[ -z "${CI_SUMMARY_JOBS_FILE:-}" ] || retries=1

attempt=1
eval_out=""
while [ "$attempt" -le "$retries" ]; do
  fetch_rc=0
  fetch_jobs_json "$TMP_DIR/jobs.json" || fetch_rc=$?
  if [ "$fetch_rc" -eq 2 ]; then
    exit 1
  elif [ "$fetch_rc" -ne 0 ]; then
    if [ "$attempt" -lt "$retries" ]; then
      sleep "$retry_delay"
      attempt=$((attempt + 1))
      continue
    fi
    exit 1
  fi

  if ! eval_out="$(jq -c --argjson matrix "$active_matrix" --arg label "$active_label" --argjson is_fork_pr "$IS_FORK_PR" -f "$TMP_DIR/eval.jq" "$TMP_DIR/jobs.json" 2>"$TMP_DIR/jq.err")"; then
    echo "summary: FAIL (jobs JSON evaluation failed: $(tr '\n' ' ' < "$TMP_DIR/jq.err"))" >&2
    exit 1
  fi

  if jq -e '.ok == true' >/dev/null 2>&1 <<<"$eval_out"; then
    neutral_count="$(jq -r '.neutral_macos | length' <<<"$eval_out")"
    neutral_fork_count="$(jq -r '.neutral_fork | length' <<<"$eval_out")"
    if [ "$neutral_count" -gt 0 ]; then
      while IFS= read -r line; do
        [ -n "$line" ] || continue
        echo "$line"
        if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
          echo "$line" >> "$GITHUB_STEP_SUMMARY"
        fi
      done < <(jq -r '.neutral_macos[] | "summary: NEUTRAL macOS no-runner cancel: \(.name) (job_id=\(.id), conclusion=\(.conclusion), runner_id=\(.runner_id // "null"), runner_name=\(.runner_name | @json), steps=\(.steps); cancelled before a macOS runner was assigned)"' <<<"$eval_out")
    fi
    if [ "$neutral_fork_count" -gt 0 ]; then
      while IFS= read -r line; do
        [ -n "$line" ] || continue
        echo "$line"
        if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
          echo "$line" >> "$GITHUB_STEP_SUMMARY"
        fi
      done < <(jq -r '.neutral_fork[] | "summary: NEUTRAL macOS fork-PR skip: \(.name) (job_id=\(.id), conclusion=\(.conclusion); self-hosted macOS runner skipped on fork PR)"' <<<"$eval_out")
    fi
    if [ "$neutral_count" -gt 0 ] && [ "$neutral_fork_count" -gt 0 ]; then
      echo "summary: PASS (all required jobs succeeded; ${neutral_count} macOS shard(s) cancelled before runner assignment and ${neutral_fork_count} skipped on fork PR treated as neutral)"
    elif [ "$neutral_count" -gt 0 ]; then
      echo "summary: PASS (all required jobs succeeded; ${neutral_count} macOS shard(s) cancelled before runner assignment treated as neutral)"
    elif [ "$neutral_fork_count" -gt 0 ]; then
      echo "summary: PASS (all required jobs succeeded; ${neutral_fork_count} macOS shard(s) skipped on fork PR treated as neutral)"
    else
      echo "summary: PASS (all required jobs verified via jobs API)"
    fi
    exit 0
  fi

  if [ "$attempt" -lt "$retries" ] && jq -e '.retryable == true' >/dev/null 2>&1 <<<"$eval_out"; then
    sleep "$retry_delay"
    attempt=$((attempt + 1))
    continue
  fi
  break
done

while IFS= read -r err; do
  [ -n "$err" ] || continue
  echo "summary: FAIL: $err" >&2
done < <(jq -r '.errors[]' <<<"$eval_out")
exit 1
