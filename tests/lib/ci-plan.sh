#!/usr/bin/env bash
# ci-plan.sh -- choose CI lane (fast vs sharded full: 5 ubuntu, 2 macOS), fast shard count, and OS matrix.
#
# Reads EVENT_NAME, BASE_SHA, PR_DRAFT, PR_MACOS_LABEL, PR_HEAD_REPO, and PR_BASE_REPO from
# the environment (never interpolated into shell text) and sums recorded suite seconds from
# tests/run-all.timings for the suites selected by `tests/run-all.sh --changed <base> --list`.
# Unlisted suites default to 10s.
#
# Buckets (pull_request with valid diff):
#   <= 180s        -> mode=fast,    fast_shards=[1]
#   181s..400s     -> mode=fast,    fast_shards=[1, 2]
#   401s..600s     -> mode=fast,    fast_shards=[1, 2, 3]
#   > 600s / error -> mode=sharded, fast_shards=[1] (ubuntu 5 shards, macOS 2 shards)
#
# OS matrix (macos=run|skip, macos_reason says why):
#   non-PR event (push, tag, nightly, dispatch)          -> ubuntu + macOS (macos-build)
#   fork PR (head repo != base repo, or repo unknown)    -> ubuntu only (self-hosted guard)
#   draft PR                                             -> ubuntu only
#   PR with the `macos` label (PR_MACOS_LABEL=true)      -> ubuntu + macOS (macos-build)
#   PR touching a MACOS_PATHS file, or diff unreadable   -> ubuntu + macOS (macos-build)
#   any other PR                                         -> ubuntu only
#
# Matrix include arrays (sharded_matrix, fast_matrix):
#   Each entry is {"os":"<runner>","shard":k,"shard_total":n}.
#   Sharded lane uses UBUNTU_SHARD_TOTAL (5) for ubuntu and MACOS_SHARD_TOTAL (2) for macOS.
#   Fast lane caps macOS shards at MACOS_FAST_SHARDS_MAX (2) while ubuntu runs 1..3.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${CI_PLAN_REPO_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
RUN_ALL="${CI_PLAN_RUN_ALL:-$REPO_ROOT/tests/run-all.sh}"
TIMINGS_FILE="${RUN_ALL_TIMINGS_FILE:-$REPO_ROOT/tests/run-all.timings}"

EVENT_NAME="${EVENT_NAME:-}"
BASE_SHA="${BASE_SHA:-}"
PR_DRAFT="${PR_DRAFT:-}"
PR_MACOS_LABEL="${PR_MACOS_LABEL:-}"
PR_HEAD_REPO="${PR_HEAD_REPO:-}"
PR_BASE_REPO="${PR_BASE_REPO:-}"

DEFAULT_WEIGHT="${CI_PLAN_DEFAULT_WEIGHT:-10}"
SHARD1_MAX="${CI_PLAN_SHARD1_MAX:-180}"
SHARD2_MAX="${CI_PLAN_SHARD2_MAX:-400}"
FAST_MAX="${CI_PLAN_FAST_MAX:-600}"
UBUNTU_SHARD_TOTAL="${CI_PLAN_UBUNTU_SHARDS:-5}"
MACOS_SHARD_TOTAL="${CI_PLAN_MACOS_SHARDS:-2}"
MACOS_FAST_SHARDS_MAX="${CI_PLAN_MACOS_FAST_MAX:-2}"

case "$DEFAULT_WEIGHT" in ''|*[!0-9]*) DEFAULT_WEIGHT=10 ;; esac
case "$SHARD1_MAX" in ''|*[!0-9]*) SHARD1_MAX=180 ;; esac
case "$SHARD2_MAX" in ''|*[!0-9]*) SHARD2_MAX=400 ;; esac
case "$FAST_MAX" in ''|*[!0-9]*) FAST_MAX=600 ;; esac
case "$UBUNTU_SHARD_TOTAL" in ''|*[!0-9]*|0*) UBUNTU_SHARD_TOTAL=5 ;; esac
case "$MACOS_SHARD_TOTAL" in ''|*[!0-9]*|0*) MACOS_SHARD_TOTAL=2 ;; esac
case "$MACOS_FAST_SHARDS_MAX" in ''|*[!0-9]*|0*) MACOS_FAST_SHARDS_MAX=2 ;; esac

# Paths where macOS behaves differently enough to test on a PR: the entry points (bin/, hooks/,
# install.sh), the macOS deploy assets, and the CI lane itself (runner, planner, workflow).
# git wraps a path holding a tab, quote or newline in double quotes, hence the optional `"`.
MACOS_PATHS='^"?(bin/|hooks/|install\.sh$|deploy/macos/|tests/run-all\.sh$|tests/lib/|\.github/workflows/test\.yml$)'

# Sets MACOS (run|skip) and MACOS_REASON. Any doubt about the diff runs macOS.
decide_macos() {
  local files hit
  if [ "$EVENT_NAME" != "pull_request" ]; then
    MACOS=run; MACOS_REASON="${EVENT_NAME:-unknown} event"; return
  fi
  if [ -z "$PR_HEAD_REPO" ] || [ -z "$PR_BASE_REPO" ] || [ "$PR_HEAD_REPO" != "$PR_BASE_REPO" ]; then
    MACOS=skip; MACOS_REASON="fork PR (self-hosted macOS skipped)"; return
  fi
  if [ "$PR_DRAFT" = "true" ]; then
    MACOS=skip; MACOS_REASON="draft PR"; return
  fi
  if [ "$PR_MACOS_LABEL" = "true" ]; then
    MACOS=run; MACOS_REASON="PR has the macos label"; return
  fi
  case "$BASE_SHA" in ""|-*) MACOS=run; MACOS_REASON="PR diff unreadable"; return ;; esac
  if ! files="$(git -C "$REPO_ROOT" -c core.quotepath=off diff --name-only --no-renames "$BASE_SHA...HEAD" -- 2>/dev/null)" \
    || [ -z "$files" ]; then
    MACOS=run; MACOS_REASON="PR diff unreadable"; return
  fi
  hit="$(env LC_ALL=C grep -aEm1 "$MACOS_PATHS" <<<"$files")" || hit=""
  if [ -n "$hit" ]; then
    MACOS=run; MACOS_REASON="PR touches $hit"
  else
    MACOS=skip; MACOS_REASON="PR touches no macOS-sensitive path (add the macos label to run it)"
  fi
}

decide_macos
if [ "$MACOS" = "run" ]; then
  MATRIX_OS='["ubuntu-latest","macos-build"]'
else
  MATRIX_OS='["ubuntu-latest"]'
fi

build_matrix_json() {
  local u_total="$1" m_total="$2"
  local out="[" sep="" k=1
  while [ "$k" -le "$u_total" ]; do
    out="${out}${sep}{\"os\":\"ubuntu-latest\",\"shard\":${k},\"shard_total\":${u_total}}"
    sep=","
    k=$((k + 1))
  done
  if [ "$MACOS" = "run" ]; then
    k=1
    while [ "$k" -le "$m_total" ]; do
      out="${out}${sep}{\"os\":\"macos-build\",\"shard\":${k},\"shard_total\":${m_total}}"
      sep=","
      k=$((k + 1))
    done
  fi
  printf '%s]' "$out"
}

emit() {
  local mode="$1" count="$2" weight="$3" shards_json="$4" shard_total="$5" msg="$6"
  local macos_fast_total="$shard_total"
  if [ "$macos_fast_total" -gt "$MACOS_FAST_SHARDS_MAX" ]; then
    macos_fast_total="$MACOS_FAST_SHARDS_MAX"
  fi
  SHARDED_MATRIX="$(build_matrix_json "$UBUNTU_SHARD_TOTAL" "$MACOS_SHARD_TOTAL")"
  FAST_MATRIX="$(build_matrix_json "$shard_total" "$macos_fast_total")"
  # One line per output key: a CR or LF in the reason must never forge another key.
  MACOS_REASON="${MACOS_REASON//$'\r'/ }"
  MACOS_REASON="${MACOS_REASON//$'\n'/ }"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    {
      printf 'mode=%s\n' "$mode"
      printf 'suite_count=%s\n' "$count"
      printf 'total_weight=%s\n' "$weight"
      printf 'fast_shards=%s\n' "$shards_json"
      printf 'fast_shard_total=%s\n' "$shard_total"
      printf 'matrix_os=%s\n' "$MATRIX_OS"
      printf 'sharded_matrix=%s\n' "$SHARDED_MATRIX"
      printf 'fast_matrix=%s\n' "$FAST_MATRIX"
      printf 'macos=%s\n' "$MACOS"
      printf 'macos_reason=%s\n' "$MACOS_REASON"
    } >> "$GITHUB_OUTPUT"
    printf '%s; macos=%s (%s)\n' "$msg" "$MACOS" "$MACOS_REASON"
  else
    printf 'mode=%s\n' "$mode"
    printf 'suite_count=%s\n' "$count"
    printf 'total_weight=%s\n' "$weight"
    printf 'fast_shards=%s\n' "$shards_json"
    printf 'fast_shard_total=%s\n' "$shard_total"
    printf 'matrix_os=%s\n' "$MATRIX_OS"
    printf 'sharded_matrix=%s\n' "$SHARDED_MATRIX"
    printf 'fast_matrix=%s\n' "$FAST_MATRIX"
    printf 'macos=%s\n' "$MACOS"
    printf 'macos_reason=%s\n' "$MACOS_REASON"
    printf '%s\n' "$msg" >&2
  fi
}

if [ "$EVENT_NAME" != "pull_request" ]; then
  emit "sharded" 0 0 "[1]" 1 "Non-PR event (${EVENT_NAME:-unknown}): using full sharded matrix (ubuntu=${UBUNTU_SHARD_TOTAL}, macos=${MACOS_SHARD_TOTAL}, os=$MATRIX_OS)."
  exit 0
fi

case "$BASE_SHA" in
  ""|-*)
    emit "sharded" 0 0 "[1]" 1 "PR base sha invalid ($BASE_SHA): falling back to full sharded matrix (ubuntu=${UBUNTU_SHARD_TOTAL}, macos=${MACOS_SHARD_TOTAL}, os=$MATRIX_OS)."
    exit 0
    ;;
esac

if ! git -C "$REPO_ROOT" rev-parse --verify --quiet "${BASE_SHA}^{commit}" >/dev/null 2>&1; then
  emit "sharded" 0 0 "[1]" 1 "PR base sha unavailable ($BASE_SHA): falling back to full sharded matrix (ubuntu=${UBUNTU_SHARD_TOTAL}, macos=${MACOS_SHARD_TOTAL}, os=$MATRIX_OS)."
  exit 0
fi

if [ ! -f "$RUN_ALL" ]; then
  emit "sharded" 0 0 "[1]" 1 "Runner missing ($RUN_ALL): falling back to full sharded matrix (ubuntu=${UBUNTU_SHARD_TOTAL}, macos=${MACOS_SHARD_TOTAL}, os=$MATRIX_OS)."
  exit 0
fi

if ! suites="$(cd "$REPO_ROOT" && bash "$RUN_ALL" --changed "$BASE_SHA" --list)"; then
  emit "sharded" 0 0 "[1]" 1 "run-all.sh --changed --list failed: falling back to full sharded matrix (ubuntu=${UBUNTU_SHARD_TOTAL}, macos=${MACOS_SHARD_TOTAL}, os=$MATRIX_OS)."
  exit 0
fi

timings_arg="$TIMINGS_FILE"
[ -r "$timings_arg" ] || timings_arg="/dev/null"

read -r bad suite_count total_weight < <(
  printf '%s\n' "$suites" | env LC_ALL=C awk -v def_w="$DEFAULT_WEIGHT" '
    FILENAME == ARGV[1] {
      if ($0 !~ /^[[:space:]]*#/ && $0 !~ /^[[:space:]]*$/) {
        split($0, f, /[[:space:]]+/)
        if (f[1] != "" && f[2] ~ /^[0-9]+$/) rec[f[1]] = f[2] + 0
      }
      next
    }
    NF {
      t = $0
      if (t !~ /^(tests|lib)\/.*\.sh$/) {
        bad = 1
        next
      }
      p = t
      sub(/\.sh$/, "", p)
      if (index(p, "tests/") == 1) {
        id = substr(p, 7)
      } else {
        sub(/\/tests\//, "/", p)
        gsub(/\//, "-", p)
        id = p
      }
      w = (id in rec) ? rec[id] : def_w
      sum += w
      cnt++
    }
    END {
      printf "%d %d %d\n", bad + 0, cnt + 0, sum + 0
    }' "$timings_arg" -
)

if [ "${bad:-1}" -ne 0 ] || [ "${suite_count:-0}" -le 0 ]; then
  emit "sharded" 0 0 "[1]" 1 "PR diff against $BASE_SHA produced unusable suite listing: falling back to full sharded matrix (ubuntu=${UBUNTU_SHARD_TOTAL}, macos=${MACOS_SHARD_TOTAL}, os=$MATRIX_OS)."
  exit 0
fi

if [ "$total_weight" -le "$SHARD1_MAX" ]; then
  mode="fast"
  shard_total=1
elif [ "$total_weight" -le "$SHARD2_MAX" ]; then
  mode="fast"
  shard_total=2
elif [ "$total_weight" -le "$FAST_MAX" ]; then
  mode="fast"
  shard_total=3
else
  mode="sharded"
  shard_total=1
fi

if [ "$mode" = "fast" ] && [ "$shard_total" -gt "$suite_count" ]; then
  shard_total="$suite_count"
fi

case "$shard_total" in
  1) fast_shards='[1]' ;;
  2) fast_shards='[1, 2]' ;;
  3) fast_shards='[1, 2, 3]' ;;
  *) fast_shards='[1]'; shard_total=1 ;;
esac

emit "$mode" "$suite_count" "$total_weight" "$fast_shards" "$shard_total" \
  "PR diff against $BASE_SHA selected $suite_count suites (weight=${total_weight}s, threshold=${FAST_MAX}s): mode=$mode, fast_shards=$fast_shards, os=$MATRIX_OS"
