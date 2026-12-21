#!/usr/bin/env bash
# test-battery-gate.sh -- /kit:final-review size gate (lib/gate/battery-gate.sh).
# Proves: a small diff SKIPs (to the light pass); a diff at light_max_lines SKIPs; a diff over
# light_max_lines RUNs; a diff over split_over_lines SPLITs; a small diff on a hard path RUNs;
# markdown and docs/verification growth does not flip SKIP to RUN; REVIEW_POLICY_FILE, env, and
# .kit.toml floors win; the working tree counts; the gate always exits 0.
set -uo pipefail
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GATE="${BATTERY_GATE:-$KIT/lib/gate/battery-gate.sh}"
fails=0
pass(){ echo "PASS $*"; }
fail(){ echo "FAIL $*"; fails=$((fails+1)); }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$WORK" 2>/dev/null || true' EXIT
export KIT_CONFIG_ROOT="$WORK/nocfg-root" KIT_CONFIG_OPERATOR="$WORK/nocfg-op"
unset BATTERY_SMALL_FLOOR REVIEW_POLICY_FILE

# make_repo <dir>: committed base on master, then a feat branch.
make_repo() {
  local d="$1"
  mkdir -p "$d/lib" "$d/docs"
  git -C "$d" init -q -b master
  git -C "$d" config user.email t@t; git -C "$d" config user.name t
  echo "base() { :; }" > "$d/lib/thing.sh"
  echo "# readme"      > "$d/README.md"
  printf '[battery]\nsize_floor = 5\n' > "$d/.kit.toml.lowfloor"
  git -C "$d" add -A; git -C "$d" commit -qm base
  git -C "$d" checkout -qb feat/x
}
gen() { local i; for i in $(seq 1 "$2"); do echo "line $i"; done >> "$1"; }
run() { bash "$GATE" "$1" master; echo "exit=$?"; }
has() { { trap '' PIPE; printf '%s' "$1" 2>/dev/null || :; } | grep -qF -- "$2"; }

D="$WORK/small"; make_repo "$D"; gen "$D/lib/thing.sh" 10; git -C "$D" commit -qam small
OUT="$(run "$D")"
has "$OUT" "SKIP: small change (10 changed lines, 1 files); run one light review pass (policy/review-policy.toml [lanes.light]), not the battery" && has "$OUT" "exit=0" \
  && pass "T1 small diff -> SKIP (light pass), exit 0" || fail "T1 got: $OUT"

D="$WORK/edge"; make_repo "$D"; gen "$D/lib/thing.sh" 200; git -C "$D" commit -qam edge
OUT="$(run "$D")"
has "$OUT" "SKIP: small change (200 changed lines, 1 files)" && has "$OUT" "exit=0" \
  && pass "T2a diff at light_max_lines (200) -> SKIP" || fail "T2a got: $OUT"

D="$WORK/large"; make_repo "$D"; gen "$D/lib/thing.sh" 201; git -C "$D" commit -qam large
OUT="$(run "$D")"
has "$OUT" "RUN" && ! has "$OUT" "SKIP" && has "$OUT" "exit=0" && pass "T2b diff over light_max_lines (201) -> RUN" || fail "T2b got: $OUT"

D="$WORK/hard"; make_repo "$D"; mkdir -p "$D/db/migrations"; echo "alter table t add c int;" > "$D/db/migrations/001.sql"
git -C "$D" add -A; git -C "$D" commit -qm hard
OUT="$(run "$D")"
has "$OUT" "RUN" && ! has "$OUT" "SKIP" && pass "T3 small diff on a hard path -> RUN" || fail "T3 got: $OUT"

D="$WORK/md"; make_repo "$D"; gen "$D/lib/thing.sh" 10; gen "$D/README.md" 500
mkdir -p "$D/docs/verification"; gen "$D/docs/verification/p.txt" 500; git -C "$D" add -A; git -C "$D" commit -qam md
OUT="$(run "$D")"
has "$OUT" "SKIP: small change (10 changed lines, 1 files)" && pass "T4 markdown + docs/verification growth does not flip SKIP" || fail "T4 got: $OUT"

D="$WORK/wt"; make_repo "$D"; gen "$D/lib/thing.sh" 201
OUT="$(run "$D")"
has "$OUT" "RUN" && ! has "$OUT" "SKIP" && pass "T5 uncommitted working-tree lines count" || fail "T5 got: $OUT"

D="$WORK/envfloor"; make_repo "$D"; gen "$D/lib/thing.sh" 10; git -C "$D" commit -qam small
OUT="$(BATTERY_SMALL_FLOOR=5 run "$D")"
has "$OUT" "RUN" && ! has "$OUT" "SKIP" && pass "T6 BATTERY_SMALL_FLOOR overrides the default" || fail "T6 got: $OUT"

D="$WORK/toml"; make_repo "$D"; git -C "$D" mv .kit.toml.lowfloor .kit.toml; git -C "$D" commit -qm cfg
gen "$D/lib/thing.sh" 10; git -C "$D" commit -qam small
OUT="$(bash "$GATE" "$D" master)"
has "$OUT" "RUN" && pass "T7 [battery] size_floor in .kit.toml overrides the default" || fail "T7 got: $OUT"

printf '[size]\nlight_max_lines = 5\nsplit_over_lines = 2000\n' > "$WORK/low-policy.toml"
D="$WORK/polfloor"; make_repo "$D"; gen "$D/lib/thing.sh" 10; git -C "$D" commit -qam small
OUT="$(REVIEW_POLICY_FILE="$WORK/low-policy.toml" run "$D")"
has "$OUT" "RUN" && ! has "$OUT" "SKIP" && has "$OUT" "exit=0" \
  && pass "T8 REVIEW_POLICY_FILE light_max_lines overrides default" || fail "T8 got: $OUT"

printf '[size]\nlight_max_lines = 5\nsplit_over_lines = 15\n' > "$WORK/split-policy.toml"
D="$WORK/polsplit"; make_repo "$D"; gen "$D/lib/thing.sh" 20; git -C "$D" commit -qam split
OUT="$(REVIEW_POLICY_FILE="$WORK/split-policy.toml" run "$D")"
has "$OUT" "SPLIT: large change (20 changed lines, 1 files; over split_over_lines=15)" && has "$OUT" "exit=0" \
  && pass "T9 REVIEW_POLICY_FILE split_over_lines -> SPLIT" || fail "T9 got: $OUT"

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAIL"; exit 1; }
