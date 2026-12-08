#!/usr/bin/env bash
# test-prove-goal-claim-replay.sh -- replay models/goal-claim.qnt traces against the real bash.
#
# The model proves the design; it says nothing about lib/goal/goal-registry.sh until a trace
# from it is replayed against the script. This driver replays three model traces with two real
# git worktrees (A, B) sharing one registry and one slug, and checks the model state after
# each step: `record` is the worktree in <slug>.goal, `holders` is every session told CLAIMED.
#
#   T1  claim(A) release(A) claim(B)       the claim moves only through a release (ClaimHeldByB)
#   T2  claim(A) claim(B)                  B is refused; A still owns the record (NoTakeover)
#   T3  claim(A) claim(A) claim(B)         an owner re-claim is allowed; B is still refused
#
# Negative control: T2 replayed against the pre-fix script (the same-slug guard stripped) must go
# RED, which is the takeover this pilot found on master: B's claim succeeded and overwrote A's.
#
# Run: bash tests/test-prove-goal-claim-replay.sh
set -uo pipefail
# Fence off the host operator kit.toml: a real operator file must not change what this suite asserts.
export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-no-operator.$$"

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REG="$KIT_DIR/lib/goal/goal-registry.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

S="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$S"' EXIT
mkdir -p "$S/A" "$S/B"
git -C "$S/A" init -q 2>/dev/null && git -C "$S/B" init -q 2>/dev/null || { echo "git init failed" >&2; exit 1; }
WT_A="$(git -C "$S/A" rev-parse --show-toplevel)"; WT_B="$(git -C "$S/B" rev-parse --show-toplevel)"

# step <reg> <session> <claim|release>: one model action, run from that session's worktree.
step() {
  local reg="$1" who="$2" act="$3" rc=0
  if [ "$act" = claim ]; then
    ( cd "$S/$who" && bash "$reg" claim demo full "src/$who/**" ) >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 0 ] && HOLDERS="$(printf '%s\n' $HOLDERS "$who" | sort -u | tr '\n' ' ')"
  else
    ( cd "$S/$who" && bash "$reg" release demo ) >/dev/null 2>&1 || rc=$?
    HOLDERS="$(printf '%s\n' $HOLDERS | grep -vx "$who" | tr '\n' ' ')"
  fi
  return "$rc"
}

# record: which session's worktree owns demo.goal ("none" when absent).
record() {
  local wt; wt="$(sed -n 's/^worktree=//p' "$GOAL_REGISTRY_DIR/demo.goal" 2>/dev/null)"
  case "$wt" in "$WT_A") echo A ;; "$WT_B") echo B ;; "") echo none ;; *) echo "?" ;; esac
}

# The model's invariants, checked on the real state after every step.
invariants_hold() {
  local h n=0 r; r="$(record)"
  for h in $HOLDERS; do n=$((n + 1)); [ "$h" = "$r" ] || return 1; done   # NoTakeover
  [ "$n" -le 1 ]                                                         # AtMostOneHolder
}

fresh() { export GOAL_REGISTRY_DIR="$S/reg.$1"; HOLDERS=""; }

# replay <reg> <name> <expect: record after the trace> <session:action>... ; 0 = matches the model
replay() {
  local reg="$1" name="$2" want="$3" s; shift 3
  fresh "$name"
  for s in "$@"; do
    step "$reg" "${s%%:*}" "${s#*:}" || true
    invariants_hold || { echo "    $name: invariant broken after $s (record=$(record) holders=$HOLDERS)"; return 1; }
  done
  [ "$(record)" = "$want" ] || { echo "    $name: record=$(record), model says $want"; return 1; }
}

echo "== replay model traces against lib/goal/goal-registry.sh =="
replay "$REG" T1 B A:claim A:release B:claim && ok "T1 claim(A) release(A) claim(B): B holds the slug" || bad "T1"
replay "$REG" T2 A A:claim B:claim && ok "T2 claim(A) claim(B): B refused, A keeps the record (NoTakeover)" || bad "T2"
replay "$REG" T3 A A:claim A:claim B:claim && ok "T3 owner re-claim allowed; B still refused" || bad "T3"

echo "== negative control: T2 against the pre-fix script must go RED =="
PRE="$S/pre/lib/goal"; mkdir -p "$PRE"
ln -s "$KIT_DIR/lib/gate" "$S/pre/lib/gate"
cp "$KIT_DIR/lib/goal/goal-lock.sh" "$PRE/"
# Strip the same-slug guard block: from its comment to its closing `fi`.
awk '/One writer per record/ { skip = 1 } skip && /^  fi$/ { skip = 0; next } !skip' "$REG" > "$PRE/goal-registry.sh"
if cmp -s "$REG" "$PRE/goal-registry.sh" || grep -q 'already claimed from worktree' "$PRE/goal-registry.sh"; then
  bad "negative control: the guard strip did not apply"
elif out="$(replay "$PRE/goal-registry.sh" T2-prefix A A:claim B:claim)"; then
  bad "negative control: T2 stayed green on the pre-fix script (the replay is vacuous)"
else
  printf '%s\n' "$out"
  ok "negative control: pre-fix T2 is RED (B took over A's claim)"
fi

echo
echo "test-prove-goal-claim-replay: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
