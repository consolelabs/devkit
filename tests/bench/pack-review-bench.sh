#!/usr/bin/env bash
# pack-review-bench.sh -- pack assembly before and after the local-git fast path and the parallel
# remote reads, under a simulated network. BASE is a git ref of this repo (default origin/master)
# extracted to a scratch dir; FIXED is this working tree. A fake gh answers from a real git repo
# after PERF_RTT seconds per call; a fake agy records the pack it is handed. Prints a markdown
# table: seconds, gh calls, speedup, whether the packs are byte-identical, and the Claude project
# dirs each script leaves behind.
# Usage: [PERF_RTT=0.5] bash tests/bench/pack-review-bench.sh [--base <ref>]
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$KIT_DIR/tests/lib/perf-world.sh"
BASE_REF="${BASE_REF:-origin/master}"
[ "${1:-}" = --base ] && BASE_REF="${2:?usage: --base <ref>}"
RTT="${PERF_RTT:-0.5}"

T="$(mktemp -d "${TMPDIR:-/tmp}/kit-bench.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)"
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
mkdir "$T/tmp" "$T/base" "$T/fx"; export TMPDIR="$T/tmp" FX="$T/fx"
perf_env "$T"
perf_install_agents "$T/bin"
export KIT_CONFIG_OPERATOR="$T/no-operator-config" PERF_RTT="$RTT" CLAUDE_CONFIG_DIR="$T/claude"
mkdir -p "$CLAUDE_CONFIG_DIR/projects"
git -C "$KIT_DIR" archive "$BASE_REF" | tar -x -C "$T/base" || { echo "cannot read $BASE_REF" >&2; exit 2; }

# run <script> <cwd> <out pack> -> sets SECS and CALLS
run() {
  local script="$1" cwd="$2" out="$3" t0; shift 3
  rm -f "$FX"/prompt.*; : > "$PERF_LOG"; t0="$(perf_now)"
  (cd "$cwd" && bash "$script" 'o/r#1' "$@" > "$T/out" 2> "$T/err") || echo "  run failed: $(tail -n 2 "$T/err")" >&2
  SECS="$(awk -v a="$t0" -v b="$(perf_now)" 'BEGIN { printf "%.1f", b - a }')"
  CALLS="$(grep -c . "$PERF_LOG")"
  cp "$FX/prompt.a" "$out" 2>/dev/null || : > "$out"
}
speed() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.1fx", a / (b > 0 ? b : 0.1) }'; }

printf '| PR | path | calls base | calls fixed | base s | fixed s | speedup | same pack |\n|---|---|---|---|---|---|---|---|\n'
for n in 10 30 40; do
  perf_build_pr "$T/p$n" "$n"
  run "$T/base/lib/review/pack-review.sh" "$T/p$n/pr" "$T/base.pack"; bs="$SECS"; bc="$CALLS"
  run "$KIT_DIR/lib/review/pack-review.sh" "$T/p$n/pr" "$T/local.pack"; ls="$SECS"; lc="$CALLS"
  run "$KIT_DIR/lib/review/pack-review.sh" "$T" "$T/remote.pack"; rs="$SECS"; rc="$CALLS"
  same_l=NO; cmp -s "$T/base.pack" "$T/local.pack" && same_l=yes
  same_r=NO; cmp -s "$T/base.pack" "$T/remote.pack" && same_r=yes
  printf '| %s files | local git | %s | %s | %s | %s | %s | %s |\n' "$n" "$bc" "$lc" "$bs" "$ls" "$(speed "$bs" "$ls")" "$same_l"
  printf '| %s files | remote, parallel | %s | %s | %s | %s | %s | %s |\n' "$n" "$bc" "$rc" "$bs" "$rs" "$(speed "$bs" "$rs")" "$same_r"
done

echo
echo "Claude project dirs left behind by one claude_light run (fake claude that files a dir unless told not to):"
for which in base fixed; do
  [ "$which" = base ] && script="$T/base/lib/review/pack-review.sh" || script="$KIT_DIR/lib/review/pack-review.sh"
  before="$(find "$CLAUDE_CONFIG_DIR/projects" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
  FAKE_CLAUDE_FLAG=1 run "$script" "$T/p10/pr" "$T/leak.pack" --role claude_light
  after="$(find "$CLAUDE_CONFIG_DIR/projects" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
  printf '  %s: %s dirs leaked\n' "$which" "$(( after - before ))"
done
