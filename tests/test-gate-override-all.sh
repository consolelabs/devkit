#!/usr/bin/env bash
# test-gate-override-all.sh -- `gate-ledger.sh override-all` writes one audited override per missing
# required gate in a single call; the ship-gate block message names it; a push with unrun gates
# stays blocked; the retired `docs` gate is no longer required but old `docs` rows still parse.
#
# Run: bash tests/test-gate-override-all.sh   (exit 0 = all green)

# shellcheck disable=SC2034  # variables are read inside the eval strings of check()
set -u   # no pipefail: the check() strings pipe into grep -q
KIT="$(cd "$(dirname "$0")/.." && pwd)"
GL="$KIT/lib/gate/gate-ledger.sh"
export KIT_CONFIG_OPERATOR="$KIT/tests/fixtures/gates-on"
LOGD="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
export DWARVES_KIT_LOG_DIR="$LOGD"
trap 'rm -rf "$LOGD" 2>/dev/null' EXIT
PASS=0; FAIL=0
check() {
  if eval "$2"; then echo "  PASS $1"; PASS=$((PASS+1)); else echo "  FAIL $1"; FAIL=$((FAIL+1)); fi
}
gl() { bash "$GL" "$@"; }
log() { cat "$LOGD/runs/$1.log" 2>/dev/null; }
nrows() { log "$1" | grep -c '| GATE |'; }

REASON="docs-only follow-up, gates covered by the parent PR"

echo "override-all: writes one row per missing required gate"
gl start oa1 full full spec-feature >/dev/null 2>&1
gl record oa1 build ran "built" >/dev/null 2>&1
OUT="$(gl override-all oa1 "$REASON" 2>&1)"; RC=$?
check "exit 0" '[ "$RC" -eq 0 ]'
check "check full passes afterwards" 'gl check full oa1 >/dev/null 2>&1'
check "build keeps its ran row, no override for it" '! log oa1 | grep -q "| GATE | build | override |"'
check "every other required gate has an override row" '[ "$(log oa1 | grep -c "| override | $REASON | via=all$")" -eq "$(gl required full | grep -vc "^build$")" ]'
check "output names the phases written" 'printf "%s" "$OUT" | grep -q "think" && printf "%s" "$OUT" | grep -q "reflect"'
check "docs is not one of the written phases" '! log oa1 | grep -q "| GATE | docs |"'
check "re-run writes nothing" 'B="$(nrows oa1)"; gl override-all oa1 "$REASON" >/dev/null 2>&1; [ "$(nrows oa1)" = "$B" ]'

echo "RED: a weak or empty reason is refused and writes nothing"
for bad in "" "short" "123456789" "xxxxxxxxxxxx" "<reason>" "   " "   ok     " "123456789 " "  <reason>  " "a        b" "  xxxxxxxxxxxx  "; do
  gl start oa2 full full spec-feature >/dev/null 2>&1
  B="$(nrows oa2)"
  gl override-all oa2 "$bad" >/dev/null 2>&1; RC=$?
  check "reason '$bad' refused (64), no rows" '[ "$RC" -eq 64 ] && [ "$(nrows oa2)" = "$B" ]'
done
gl override-all oa2 >/dev/null 2>&1; RC=$?
check "missing reason argument refused (64)" '[ "$RC" -eq 64 ]'
gl override-all oa2 "$REASON" --bogus >/dev/null 2>&1; RC=$?
check "unknown flag refused (64)" '[ "$RC" -eq 64 ]'
gl override-all oa2 "$REASON" --lane nosuch >/dev/null 2>&1; RC=$?
check "unknown lane fails closed (1)" '[ "$RC" -eq 1 ] && ! log oa2 | grep -q "| override |"'
gl check full oa2 >/dev/null 2>&1; RC=$?
check "the gates stay unmet after every refusal" '[ "$RC" -eq 1 ]'

echo "override-all: --phases limits the set and refuses a gate that is not missing"
gl start oa3 full full spec-feature >/dev/null 2>&1
gl record oa3 build ran "built" >/dev/null 2>&1
gl override-all oa3 "$REASON" --phases think,design >/dev/null 2>&1; RC=$?
check "subset written" '[ "$RC" -eq 0 ] && log oa3 | grep -q "| GATE | think | override |" && log oa3 | grep -q "| GATE | design | override |" && ! log oa3 | grep -q "| GATE | review | override |"'
B="$(nrows oa3)"
gl override-all oa3 "$REASON" --phases review,build >/dev/null 2>&1; RC=$?
check "a phase that already ran is refused (64), nothing written" '[ "$RC" -eq 64 ] && [ "$(nrows oa3)" = "$B" ]'
gl override-all oa3 "$REASON" --phases nonsense >/dev/null 2>&1; RC=$?
check "an unknown phase is refused (64)" '[ "$RC" -eq 64 ]'
B="$(nrows oa3)"
for emptyp in "" "," " , " ",,"; do
  gl override-all oa3 "$REASON" --phases "$emptyp" >/dev/null 2>&1; RC=$?
  check "RED: --phases '$emptyp' names nothing: refused (64), never 'all'" '[ "$RC" -eq 64 ] && [ "$(nrows oa3)" = "$B" ]'
done
gl start oa5 full full spec-feature >/dev/null 2>&1
gl override-all oa5 "$REASON" --phases think,think,think >/dev/null 2>&1; RC=$?
check "a repeated phase writes one row" '[ "$RC" -eq 0 ] && [ "$(log oa5 | grep -c "| GATE | think | override |")" -eq 1 ]'
gl start oa6 full full spec-feature >/dev/null 2>&1
gl override-all oa6 "$REASON" --phases "*" >/dev/null 2>&1; RC=$?
check "a glob in --phases is a plain name, refused (64), nothing expanded" '[ "$RC" -eq 64 ] && [ "$(nrows oa6)" -eq "$(nrows oa6)" ] && ! log oa6 | grep -q "| override |"'

echo "override-all: a shared reason does not trip the per-gate guard, and the guard still holds for hand overrides"
gl start oa4 normal normal spec-feature >/dev/null 2>&1
gl override-all oa4 "$REASON" >/dev/null 2>&1
gl override oa4 grill "$REASON" >/dev/null 2>&1; RC=$?
check "hand override reusing the bulk reason on another gate is still refused (65)" '[ "$RC" -eq 65 ]'

echo "override-all: the written rows stay valid ledger rows"
check "rows pass the ledger-event conform contract" 'bash "$KIT/lib/stats/tests/lib/conform.sh" check "$(log oa1 | grep "| override |" | head -1)" | grep -q "^PASS GATE"'
check "the writer tag is the only via field" '[ "$(log oa1 | grep "| override |" | head -1 | grep -o "via=[a-z-]*" | tr "\n" " ")" = "via=all " ]'

echo "docs gate cut: no lane requires it, old rows still parse"
for l in tiny normal full bug backfill; do
  check "required $l has no docs" '! gl required "$l" | grep -qx docs'
  check "plan $l has no docs" '! gl plan "$l" | grep -qw docs'
done
{
  echo "2026-12-01T00:00:00Z | START | lane=full classified=full type=spec-feature repo=x"
  echo "2026-12-01T00:00:01Z | GATE | docs | ran | files=3"
  echo "2026-12-01T00:00:02Z | GATE | build | ran | built"
} > "$LOGD/runs/old1.log"
check "show reads an old docs row" 'gl show old1 2>&1 | grep -q "| GATE | docs | ran | files=3"'
check "progress still renders" 'gl progress old1 full >/dev/null 2>&1'
check "descent still renders" 'gl descent old1 full >/dev/null 2>&1'
check "check reports only the real gaps, never docs" '! gl check full old1 2>&1 | grep -q "docs"'
check "recording a docs row still works" 'gl record old1 docs ran "again" >/dev/null 2>&1'
PROJ="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
git init -q -b master "$PROJ"; git -C "$PROJ" config user.email t@t; git -C "$PROJ" config user.name t
printf '[lane.backfill]\nphases = ["think", "review", "docs"]\nlight = ["think"]\n' > "$PROJ/.kit.toml"
git -C "$PROJ" add -A; git -C "$PROJ" commit -qm cfg
ERR="$(KIT_PROJECT_ROOT="$PROJ" gl required backfill 2>&1 >/dev/null)"
check "a project lane override that still lists docs is accepted, not 'unknown phase'" '! printf "%s" "$ERR" | grep -q "unknown phase"'
check "and it still requires docs for that project" 'KIT_PROJECT_ROOT="$PROJ" gl required backfill 2>/dev/null | grep -qx docs'

echo "ship-gate: a feature push is never blocked on ledger gaps; the merge stage blocks and names override-all"
mkrepo() {
  git init -q -b master "$1"; git -C "$1" config user.email t@t; git -C "$1" config user.name t
  mkdir -p "$1/docs/specs" "$1/docs/verification" "$1/docs/implementation-notes"
  echo marker > "$1/docs/verification/README.md"
  git -C "$1" add -A; git -C "$1" commit -qm init
}
VERB="pu""sh"   # split: the hook under test matches the push command text, so this file never spells it whole
# shellcheck disable=SC2069  # stderr is the capture, stdout (the JSON notice) goes to a file on purpose
# gate <repo> <stage> [branch-ref]: runs the hook; prints its stderr, then rc=<exit>. stdout (the JSON notice) goes to JSON.
gate() { ( cd "$1" && printf '{"tool_input":{"command":"git %s -u origin %s"}}' "$VERB" "${3:-HEAD}" \
  | env -u KIT_SHIP_GATE_STAGE ${2:+KIT_SHIP_GATE_STAGE="$2"} CLAUDE_PLUGIN_ROOT="$KIT" bash "$KIT/hooks/ship-gate.sh" 2>&1 >"$LOGD/json.out"; echo "rc=$?" ); }
mkspec() { # <repo> <slug> <lane>
  git -C "$1" switch -qc "feat/$2"
  printf '# Spec: x\nStatus: DRAFT\nLane: %s\n' "$3" > "$1/docs/specs/SPEC-001-$2.md"
  printf '# Notes\nNo deviations; matches the spec verbatim\n' > "$1/docs/implementation-notes/$2.md"
  git -C "$1" add -A; git -C "$1" commit -qm spec
}
R="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; mkrepo "$R"; mkspec "$R" oashipgate full
OUT="$(gate "$R" "")"
check "feature push with the stage env UNSET (the real hook) passes (rc=0)" 'printf "%s" "$OUT" | grep -q "rc=0"'
OUT="$(gate "$R" push)"
check "feature push with 12 unrun gates passes (rc=0)" 'printf "%s" "$OUT" | grep -q "rc=0"'
check "the push notice (JSON) says what the merge still needs and names override-all" 'jq -r .systemMessage "$LOGD/json.out" | grep -q "Before this branch can merge" && jq -r .systemMessage "$LOGD/json.out" | grep -q "override-all oashipgate"'
check "the notice lists the missing gates, never docs" 'jq -r .systemMessage "$LOGD/json.out" | grep -q "^  - think$" && ! jq -r .systemMessage "$LOGD/json.out" | grep -q "^  - docs$"'
OUT="$(gate "$R" merge)"
check "RED: the same branch at the merge stage is blocked (rc=2)" 'printf "%s" "$OUT" | grep -q "rc=2"'
check "merge block lists several steps" '[ "$(printf "%s" "$OUT" | grep -c "^  - ")" -gt 1 ]'
check "merge block prints no rule codes" '! printf "%s" "$OUT" | grep -q "MISSING-"'
check "merge block suggests the single override-all command" 'printf "%s" "$OUT" | grep -q "override-all oashipgate .*--lane full"'
check "merge block never asks for docs" '! printf "%s" "$OUT" | grep -q "^  - docs$"'
gl override-all oashipgate "$REASON" --lane full >/dev/null 2>&1
check "after override-all the merge stage passes" 'gate "$R" merge | grep -q "rc=0"'
R2="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; mkrepo "$R2"; mkspec "$R2" oashortreason full
gl override-all oashortreason "ok" --lane full >/dev/null 2>&1
check "RED: a short reason leaves the merge stage blocked (fail closed)" 'gate "$R2" merge | grep -q "rc=2"'
echo x > "$R2/f.txt"; git -C "$R2" add -A; git -C "$R2" commit -qm c
check "RED: a push onto the default branch is still blocked at the push stage (rc=2)" 'gate "$R2" push master | grep -q "rc=2"'
check "RED: ... and with a branch refspec onto the default branch" 'gate "$R2" push HEAD:master | grep -q "rc=2"'
# gate_cmd <repo> <stage|""> <command text>: the hook on an arbitrary Bash command; "" leaves the stage env unset
gate_cmd() { ( cd "$1" && jq -n --arg cwd "$1" --arg cmd "$3" '{cwd: $cwd, tool_input: {command: $cmd}}' \
  | env -u KIT_SHIP_GATE_STAGE ${2:+KIT_SHIP_GATE_STAGE="$2"} CLAUDE_PLUGIN_ROOT="$KIT" bash "$KIT/hooks/ship-gate.sh" >/dev/null 2>&1; echo "rc=$?" ); }
gate_flag() { ( cd "$1" && printf '{"tool_input":{"command":"git %s %s origin HEAD"}}' "$VERB" "$2" \
  | KIT_SHIP_GATE_STAGE=push CLAUDE_PLUGIN_ROOT="$KIT" bash "$KIT/hooks/ship-gate.sh" >/dev/null 2>&1; echo "rc=$?" ); }
# The parser unquotes shell words, so a quoted or escaped force flag or +refspec is still a plain force push.
GP="git $VERB"
check "a --force-with-lease push of a feature branch is a feature push: it defers too" '[ "$(gate_cmd "$R2" push "$GP --force-with-lease origin HEAD")" = rc=0 ]'
check "RED: the same lease push at the merge stage is blocked" '[ "$(gate_cmd "$R2" merge "$GP --force-with-lease origin HEAD")" = rc=2 ]'
check "RED: a quoted \"--force\" is blocked at the push stage" '[ "$(gate_cmd "$R2" push "$GP \"--force\" origin HEAD")" = rc=2 ]'
check "RED: an escaped \\--force is blocked at the push stage" '[ "$(gate_cmd "$R2" push "$GP \\--force origin HEAD")" = rc=2 ]'
check "RED: a quoted +refspec is blocked at the push stage" '[ "$(gate_cmd "$R2" push "$GP origin \"+HEAD:refs/heads/feat/oashortreason\"")" = rc=2 ]'
check "RED: a plain +refspec is blocked at the push stage" '[ "$(gate_cmd "$R2" push "$GP origin +HEAD:refs/heads/feat/oashortreason")" = rc=2 ]'
check "the same branch without a force flag still passes at the push stage" '[ "$(gate_cmd "$R2" push "$GP -u origin HEAD")" = rc=0 ]'
for st in bogus PUSH Push merge1 "push "; do
  check "RED: unknown stage value '$st' fails closed as merge (rc=2)" '[ "$(gate_cmd "$R2" "$st" "$GP -u origin HEAD")" = rc=2 ]'
done
# An explicitly EMPTY stage is set, not unset: it must fail closed as merge, never read as the push default.
gate_empty() { ( cd "$1" && jq -n --arg cwd "$1" --arg cmd "$2" '{cwd: $cwd, tool_input: {command: $cmd}}' \
  | env KIT_SHIP_GATE_STAGE= CLAUDE_PLUGIN_ROOT="$KIT" bash "$KIT/hooks/ship-gate.sh" >/dev/null 2>&1; echo "rc=$?" ); }
check "RED: KIT_SHIP_GATE_STAGE set to the empty string fails closed as merge (rc=2)" '[ "$(gate_empty "$R2" "$GP -u origin HEAD")" = rc=2 ]'
check "stage env unset still defers (rc=0)" '[ "$(gate_cmd "$R2" "" "$GP -u origin HEAD")" = rc=0 ]'
R3="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; mkrepo "$R3"; mkspec "$R3" oaoutcome full
gate_cmd "$R3" "" "$GP -u origin HEAD" >/dev/null
check "a deferred push writes exactly one OUTCOME ship end row, caught=false" '[ "$(log oaoutcome | grep -c "| OUTCOME | ship | end |")" -eq 1 ] && log oaoutcome | grep "| OUTCOME | ship | end |" | grep -q "caught=false"'
for fl in --force -f -uf; do
  check "RED: a force push ($fl) with gates missing is blocked even at the push stage" 'gate_flag "$R2" "$fl" | grep -q "rc=2"'
done

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
