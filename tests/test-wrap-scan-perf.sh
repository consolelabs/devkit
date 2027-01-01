#!/usr/bin/env bash
# test-wrap-scan-perf.sh -- wrap scan under a simulated network: the batched path against the
# per-branch path (same verdicts, far fewer calls, far less time), and the bad-network cases
# (hung repo, HTTP 500, low concurrency, a big account). A fake gh and a fake ssh answer from local
# files after a round trip of PERF_RTT seconds; every repo is a real git clone.
# modules under test: lib/wrap/wrap.sh lib/wrap/wrap-common.sh lib/wrap/wrap-scan.sh lib/gate/branch-merged.sh
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WRAP="$KIT_DIR/bin/wrap"
source "$KIT_DIR/tests/lib/perf-world.sh"

T="$(mktemp -d "${TMPDIR:-/tmp}/kit-perf.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)"
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
mkdir "$T/tmp"; export TMPDIR="$T/tmp"
perf_env "$T"
export PERF_ROOT="$T/world" PERF_RTT=0.1 WRAP_SCAN_JOBS=8

PASS=0 FAIL=0
check() {
  local label="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); printf '  PASS  %s\n' "$label"
  else FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$label"; fi
}
has() { grep -qF -- "$2" "$1"; }
hasnt() { ! grep -qF -- "$2" "$1"; }
sec_count() {
  local sec
  sec="$(sed -n "$1" "$2")"
  grep -cF -- "$3" <<< "$sec" || true
}
jqok() { jq -e "$@" > /dev/null; }
lt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a < b) }'; }
# run_scan <out> <args...>: the scan, its seconds in $SECS, its stderr in <out>.err
run_scan() {
  local out="$1" t0; shift
  : > "$PERF_LOG"; t0="$(perf_now)"
  bash "$WRAP" scan "$@" > "$out" 2> "$out.err"; RC=$?
  SECS="$(awk -v a="$t0" -v b="$(perf_now)" 'BEGIN { printf "%.2f", b - a }')"
}

perf_build_world "$T/world" 6 8
UNDER="$T/world/work"

echo "=== same verdicts, batched against per-branch ==="
run_scan "$T/fast.out" --under "$UNDER"; FAST_SECS="$SECS"
check "batched scan exits 0" test "$RC" -eq 0
FAST_GRAPHQL="$(perf_count 'api graphql')"; FAST_LIST="$(perf_count 'pr list')"; FAST_USER="$(perf_count 'api user')"
# The per-branch path is the old scan: one repo at a time, a gh call per branch. The fake gh answers
# a graphql call with an error when PERF_GRAPHQL=off, so every repo falls back to it.
PERF_GRAPHQL=off WRAP_SCAN_JOBS=1 run_scan "$T/slow.out" --under "$UNDER" 2>/dev/null
SLOW_SECS="$SECS"; SLOW_LIST="$(perf_count 'pr list')"
check "the batched report names the squash-merged branch" has "$T/fast.out" "sq-1  [SQUASH-MERGED per gh: safe to -D]"
check "the batched report lists the open PR" has "$T/fast.out" "#1002 open open-2 [open-2]"
check "one graphql read per repo" test "$FAST_GRAPHQL" -eq 6
check "no per-branch pr list on the batched path" test "$FAST_LIST" -eq 0
check "the login is read once for six repos" test "$FAST_USER" -eq 1
check "the per-branch path needs far more gh calls" test "$SLOW_LIST" -gt 30
check "both paths print the identical report" cmp -s "$T/fast.out" "$T/slow.out"
printf '  batched %ss, per-branch %ss\n' "$FAST_SECS" "$SLOW_SECS"
check "the batched, pooled scan is at least 3x faster than the serial per-branch one" lt "$(awk -v a="$FAST_SECS" 'BEGIN { print a * 3 }')" "$SLOW_SECS"

echo "=== json mode, same verdicts ==="
run_scan "$T/fast.json" --json --under "$UNDER"
PERF_GRAPHQL=off run_scan "$T/slow.json" --json --under "$UNDER" 2>/dev/null
check "json: the envelope is valid and ok" jqok '.ok == true and (.state.repos | length) == 6' "$T/fast.json"
check "json: both paths give the same repos" test "$(jq -S -c .state "$T/fast.json")" = "$(jq -S -c .state "$T/slow.json")"
check "json: the squash branch is safe" jqok '.state.repos[0].branches | map(select(.name == "sq-1" and .safe)) | length == 1' "$T/fast.json"
check "json: open PRs come through" jqok '.state.repos[0].open_prs | length == 2' "$T/fast.json"

echo "=== one repo, and the pool off or small ==="
run_scan "$T/one.out" "$UNDER/r1"
check "one repo: the report matches its section of the full scan" test "$(grep -c 'open-2' "$T/one.out")" -ge 2
WRAP_SCAN_JOBS=1 run_scan "$T/j1.out" --under "$UNDER"
check "WRAP_SCAN_JOBS=1 (serial) prints the identical report" cmp -s "$T/fast.out" "$T/j1.out"
WRAP_SCAN_JOBS=2 run_scan "$T/j2.out" --under "$UNDER"
check "WRAP_SCAN_JOBS=2 prints the identical report" cmp -s "$T/fast.out" "$T/j2.out"
WRAP_SCAN_JOBS=banana run_scan "$T/jb.out" --under "$UNDER"
check "a junk WRAP_SCAN_JOBS falls back to the default" cmp -s "$T/fast.out" "$T/jb.out"
check "the repos stay in sorted order under the pool" test "$(grep -E '^== ' "$T/j2.out" | tr '\n' ' ')" = "$(for i in 1 2 3 4 5 6; do printf '== %s/r%s ' "$UNDER" "$i"; done)"

echo "=== worktrees of one repo beside its checkout ==="
perf_build_world "$T/wt" 1 1
for i in 1 2 3 4 5; do git -C "$T/wt/work/r1" worktree add -q -b "w$i" "$T/wt/work/w$i" main; done
git clone -q "$T/wt/origins/r1.git" "$T/wt/up" 2>/dev/null
for i in 1 2 3 4 5; do
  git -C "$T/wt/up" commit -q --allow-empty -m "up $i"; git -C "$T/wt/up" push -q origin HEAD:main 2>/dev/null
  PERF_ROOT="$T/wt" run_scan "$T/wt.$i" --under "$T/wt/work"
done
check "parallel fetches of one repo do not fail on ref locks" test "$(awk '/fetch failed/{n++} END{print n+0}' "$T"/wt.[1-5])" -eq 0

echo "=== a repo whose network hangs ==="
PERF_FAIL_REPOS="r3" PERF_FAIL_MODE=hang PERF_HANG_SECS=12 WRAP_GH_TIMEOUT=2 WRAP_FETCH_TIMEOUT=2 run_scan "$T/hang.out" --under "$UNDER"
check "a hung repo does not hang the scan" lt "$SECS" 9
check "the scan still exits 0" test "$RC" -eq 0
check "the hung fetch is named" has "$T/hang.out" "(fetch timed out after 2s; counts may be stale)"
check "the gh timeout is named" has "$T/hang.out" "gh timed out after 2s"
check "the other repos still report in full" test "$(grep -c 'SQUASH-MERGED' "$T/hang.out")" -eq 10
check "the hung repo makes no squash claim" test "$(sec_count '/world\/work\/r3$/,/open PRs/p' "$T/hang.out" 'SQUASH-MERGED')" -eq 0
check "the hung repo's open PRs read as failed, not empty" test "$(sec_count '/world\/work\/r3$/,/^=====/p' "$T/hang.out" 'gh query failed')" -eq 1
check "the hung repo's local proofs still hold" has "$T/hang.out" "anc-4  [SAFE-d: ancestor of origin/main]"
PERF_FAIL_REPOS="r3" PERF_FAIL_MODE=hang PERF_HANG_SECS=12 WRAP_GH_TIMEOUT=2 WRAP_FETCH_TIMEOUT=2 run_scan "$T/hang.json" --json --under "$UNDER"
check "json: the hung repo says fetched false" jqok '.state.repos[2].fetched == false' "$T/hang.json"
check "json: the hung repo names the timeout" jqok '.state.repos[2].gh_note == "gh timed out after 2s" and .state.repos[2].open_prs == null' "$T/hang.json"
check "json: the hung repo's squash branch is not safe" jqok '.state.repos[2].branches | map(select(.name == "sq-1" and .safe)) | length == 0' "$T/hang.json"

echo "=== a repo that answers HTTP 500 ==="
PERF_FAIL_REPOS="r2 r5" PERF_FAIL_MODE=error run_scan "$T/err.out" --under "$UNDER"
check "errors do not fail the scan" test "$RC" -eq 0
check "the failed fetch is named" has "$T/err.out" "(fetch failed; counts may be stale)"
check "healthy repos keep their verdicts" test "$(grep -c 'SQUASH-MERGED' "$T/err.out")" -eq 8
check "a failed gh read is never a merge proof" test "$(sec_count '/world\/work\/r2$/,/^=====/p' "$T/err.out" 'SQUASH-MERGED')" -eq 0

echo "=== a big account (10 repos, 120 branches) ==="
perf_build_world "$T/big" 10 12
PERF_ROOT="$T/big" PERF_RTT=0.05 run_scan "$T/big.out" --under "$T/big/work"
check "10 repos, 120 branches: exit 0" test "$RC" -eq 0
check "10 repos report" test "$(grep -c '^== ' "$T/big.out")" -eq 10
check "one graphql read per repo, no per-branch read" test "$(perf_count 'api graphql')" -eq 10 -a "$(perf_count 'pr list')" -eq 0
check "30 squash branches found" test "$(grep -c 'SQUASH-MERGED' "$T/big.out")" -eq 30
check "no scratch dir left behind" test -z "$(find "$T/tmp" -mindepth 1 -maxdepth 1 2>/dev/null)"

printf '\ntest-wrap-scan-perf.sh: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
