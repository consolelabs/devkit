#!/usr/bin/env bash
# wrap-scan-bench.sh -- `wrap scan` before and after the batched, pooled scan, under a simulated
# network. BASE is a git ref of this repo (default origin/master) extracted to a scratch dir; FIXED
# is this working tree. A fake gh and a fake ssh answer from local files after PERF_RTT seconds per
# call; every repo is a real git clone. Prints a markdown table: seconds, network calls, speedup,
# and whether the two reports are byte-identical.
# Usage: [PERF_RTT=0.5] [BENCH_SKIP="huge slow"] bash tests/bench/wrap-scan-bench.sh [--base <ref>]
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$KIT_DIR/tests/lib/perf-world.sh"
BASE_REF="${BASE_REF:-origin/master}"
[ "${1:-}" = --base ] && BASE_REF="${2:?usage: --base <ref>}"
RTT="${PERF_RTT:-0.5}"
SKIP=" ${BENCH_SKIP:-} "

T="$(mktemp -d "${TMPDIR:-/tmp}/kit-bench.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)"
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
mkdir "$T/tmp" "$T/base"; export TMPDIR="$T/tmp"
perf_env "$T"
git -C "$KIT_DIR" archive "$BASE_REF" | tar -x -C "$T/base" || { echo "cannot read $BASE_REF" >&2; exit 2; }

# timed <wrap dir> <out> <args...> -> sets SECS and CALLS
timed() {
  local dir="$1" out="$2" t0; shift 2
  : > "$PERF_LOG"; t0="$(perf_now)"
  bash "$dir/bin/wrap" scan "$@" > "$out" 2> "$out.err"
  SECS="$(awk -v a="$t0" -v b="$(perf_now)" 'BEGIN { printf "%.1f", b - a }')"
  CALLS="$(grep -c . "$PERF_LOG")"
}

printf '| scenario | RTT | calls base | calls fixed | base s | fixed s | speedup | same report |\n|---|---|---|---|---|---|---|---|\n'
# scenario <name> <repos> <branches> <rtt> <jobs> <mode: single|under> [fixed-only]
scenario() {
  local name="$1" repos="$2" brs="$3" rtt="$4" jobs="$5" mode="$6" only="${7:-}" root="$T/w-$1" bs=n/a bc=n/a fs fc same=n/a
  case "$SKIP" in *" $name "*) return ;; esac
  perf_build_world "$root" "$repos" "$brs"
  export PERF_ROOT="$root" PERF_RTT="$rtt" WRAP_SCAN_JOBS="$jobs"
  if [ "$mode" = single ]; then set -- "$root/work/r1"; else set -- --under "$root/work"; fi
  if [ -z "$only" ]; then timed "$T/base" "$T/base.out" "$@"; bs="$SECS"; bc="$CALLS"; fi
  timed "$KIT_DIR" "$T/fixed.out" "$@"; fs="$SECS"; fc="$CALLS"
  local speed=n/a
  if [ -z "$only" ]; then
    if cmp -s "$T/base.out" "$T/fixed.out"; then same=yes; else same=NO; fi
    speed="$(awk -v a="$bs" -v b="$fs" 'BEGIN { printf "%.1fx", a / (b > 0 ? b : 0.1) }')"
  fi
  printf '| %s | %ss | %s | %s | %s | %s | %s | %s |\n' "$name" "$rtt" "$bc" "$fc" "$bs" "$fs" "$speed" "$same"
}
scenario single-20 1 20 "$RTT" 8 single
scenario under-30x4 30 4 "$RTT" 8 under
scenario huge-50x4 50 4 "$RTT" 8 under
scenario slow-2s 5 4 2 8 under
scenario low-jobs-2 30 4 "$RTT" 2 under fixed-only
