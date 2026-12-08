#!/usr/bin/env bash
# test-prove.sh -- lib/prove/run.sh, the opt-in model check runner.
#
# Runs every verb against a fake `quint` shim on PATH, so the suite needs no Node, no JVM and
# no real prover, and never skips for a missing one. The shim prints the output shapes the real
# Quint 0.35 printed for a pass, a violation, a parse error and a type error (all real errors
# exit 1, which is why the runner's RED classifier reads the output, never the exit code).
#
# Load-bearing checks: a missing tool, a timeout and a disabled module never exit 0; a parse or
# type error is never counted as RED; the record never carries a code-proof token that
# lib/gate/proof-ledger.sh accepts. Its own negative control: a runner whose RED classifier
# trusts the exit code alone must fail the load-error case.
#
# Run: bash tests/test-prove.sh
set -uo pipefail
# Fence off the host operator kit.toml: a real operator file must not change what this suite asserts.
export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-no-operator.$$"

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export KIT_CONFIG_ROOT="$KIT_DIR"
RUNNER="$KIT_DIR/lib/prove/run.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
expect() {  # <name> <want-rc> <got-rc> [<pattern> <output>]
  if [ "$2" != "$3" ]; then bad "$1 (rc=$3, want $2)"; return; fi
  if [ "$#" -ge 5 ] && ! printf '%s\n' "$5" | grep -qE -- "$4"; then bad "$1 (no /$4/ in output)"; return; fi
  ok "$1"
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
SHIMS="$WORK/bin"; EMPTY="$WORK/empty"; P="$WORK/proj"
mkdir -p "$SHIMS" "$EMPTY" "$P/models" "$P/tools" "$P/lib" "$P/docs"

# --- the fake prover -----------------------------------------------------------
cat > "$SHIMS/quint" <<'SHIM'
#!/usr/bin/env bash
# Fake quint: an invariant holds while its `@negctl:<Inv>` tag line is in the model;
# not(W) is violated when the model has a `reach: W` line.
model="$2"; shift 2; collect=0; invs=()
for a in "$@"; do
  case "$a" in
    --invariant=*) invs+=("${a#--invariant=}") ;;
    --invariants) collect=1 ;;
    --*) collect=0 ;;
    *) [ "$collect" = 1 ] && invs+=("$a") ;;
  esac
done
[ -n "${FAKE_QUINT_SLEEP:-}" ] && sleep "$FAKE_QUINT_SLEEP"
if grep -q PARSE_ERROR "$model"; then
  printf '\n Error [QNT000]: no viable alternative at input %s\n\nerror: parsing failed\n' "'val='"; exit 1
fi
violate() {
  if [ "${FAKE_QUINT_BREAK:-}" = typecheck ]; then
    printf '%s\n' "  holders.size() <= \"x\"" "error: typechecking failed"; exit 1
  fi
  printf '%s\n' "An example execution:" "" "[State 0] { record: \"none\" }" "" "[State 1] { record: \"A\" }" "" \
    "[violation] Found an issue (11ms at 1273 traces/second)." "  ❌ ${FAKE_QUINT_NAME:-$1}" \
    "Use --verbosity=3 to show executions." "error: Invariant violated"
  exit 1
}
for inv in "${invs[@]}"; do
  case "$inv" in
    not\(*\)) w="${inv#not(}"; w="${w%)}"; grep -q "reach: $w" "$model" && violate "$inv" ;;
    *) [ -n "${FAKE_QUINT_VACUOUS:-}" ] || grep -q "@negctl:$inv" "$model" || violate "$inv" ;;
  esac
done
printf '%s\n' "[State 0] { record: \"none\" }" "[ok] No violation found (31ms at 322581 traces/second)."
exit 0
SHIM
chmod +x "$SHIMS/quint"

# --- the fixture project ----------------------------------------------------------
cat > "$P/models/demo.qnt" <<'EOF'
module demo {
  action claim(w) = guard // @negctl:Safe @negctl:One
  action steal(w) = nothing
  val idle = 1
  reach: ReachA
}
EOF
printf 'guard // @negctl:Safe\n' > "$P/models/untagged.qnt"
printf 'module broken {\n  PARSE_ERROR\n}\n' > "$P/models/broken.qnt"
printf 'echo ok\n' > "$P/lib/demo.sh"
# A repo's own checker (tool = "cmd"): reuses the shim, and prints code-proof tokens on purpose.
cat > "$P/tools/walk.sh" <<'EOF'
echo "Verdict: PASS"; echo "NEGATIVE CONTROL"; echo "Exit: 0"; echo "Command: walk"
IFS=, read -r -a invs <<< "$PROVE_INVARIANT"
exec quint run "$PROVE_MODEL" --invariants "${invs[@]}"
EOF
cat > "$P/docs/SYSTEM-DESIGN.md" <<'EOF'
```uml
id: demo-states
type: state
states:
  - {name: idle, initial: true}
  - {name: held}
transitions:
  - {from: idle, to: held, event: claim}
  - {from: held, to: idle, event: release}
```
EOF
write_cfg() {  # <enabled> <budget>
  cat > "$P/.kit.toml" <<EOF
[prove]
enabled = $1
budget_seconds = "$2"

[prove.demo]
tool       = "quint"
file       = "models/demo.qnt"
binds      = "lib/demo.sh"
invariants = "Safe,One"
witnesses  = "ReachA"
mode       = "simulate"
max_steps  = "5"
sheet      = "demo-states"

[prove.nowit]
tool       = "quint"
file       = "models/demo.qnt"
invariants = "Safe"
witnesses  = "ReachB"

[prove.untagged]
tool       = "quint"
file       = "models/untagged.qnt"
invariants = "Safe,Other"

[prove.broken]
tool       = "quint"
file       = "models/broken.qnt"
invariants = "Safe"

[prove.walk]
tool       = "cmd"
file       = "models/demo.qnt"
command    = "bash tools/walk.sh"
invariants = "Safe"
witnesses  = "ReachA"
EOF
}
write_cfg true 20
git -C "$P" init -q 2>/dev/null && git -C "$P" checkout -q -b feat/prove-demo
git -C "$P" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init

run() {  # [runner=<path>] <verb> <args...>: run in the fixture with the shim on PATH
  local r="$RUNNER"
  case "${1:-}" in runner=*) r="${1#runner=}"; shift ;; esac
  ( cd "$P" && KIT_PROJECT_ROOT="$P" PATH="$SHIMS:$PATH" bash "$r" "$@" ) 2>&1
}
nopath() { ( cd "$P" && KIT_PROJECT_ROOT="$P" PATH="$EMPTY:/usr/bin:/bin" bash "$RUNNER" "$@" ) 2>&1; }

# The RED-classifier load-error case, shared with the negative control below.
load_error_case() {  # <runner>
  local o rc=0
  o="$(FAKE_QUINT_BREAK=typecheck run runner="$1" negctl demo Safe)" || rc=$?
  [ "$rc" -eq 1 ] && printf '%s' "$o" | grep -q 'reason=red-was-load-error'
}

echo "== detect =="
o="$(run detect)"; rc=$?
expect "detect lists quint as found from PATH" 0 "$rc" '^found quint$' "$o"
o="$(nopath detect quint)"; rc=$?
expect "detect <tool> exits 1 when the tool is missing" 1 "$rc" '^missing quint$' "$o"

echo "== check =="
o="$(run check demo)"; rc=$?
expect "check: all invariants hold -> PROVE-GREEN" 0 "$rc" '^PROVE-GREEN inv=Safe,One mode=simulate max_steps=5$' "$o"
o="$(FAKE_QUINT_NAME=Safe run check untagged)"; rc=$?
expect "check: a violated invariant fails" 1 "$rc" 'reason=violation' "$o"
o="$(run check broken)"; rc=$?
expect "check: a parse error fails as model-error" 1 "$rc" 'reason=model-error' "$o"

echo "== fail closed =="
for v in "check demo" "negctl demo Safe" "witness demo ReachA" "record demo --out $WORK/x.md"; do
  # shellcheck disable=SC2086  # $v is a verb and its args, split on purpose
  o="$(nopath $v)"; rc=$?
  expect "missing quint: '$v' never exits 0" 2 "$rc" 'reason=tool-missing' "$o"
done
write_cfg true 1
o="$(FAKE_QUINT_SLEEP=6 run check demo)"; rc=$?
expect "timeout past budget_seconds fails closed" 2 "$rc" 'reason=timeout budget_seconds=1' "$o"
write_cfg false 20
o="$(run check demo)"; rc=$?
expect "enabled = false refuses, never a green skip" 2 "$rc" 'reason=disabled' "$o"
write_cfg true 20
o="$(run check nosuch)"; rc=$?
expect "an id with no table refuses" 2 "$rc" 'reason=no-model' "$o"

echo "== negctl =="
before="$(cksum < "$P/models/demo.qnt")"
o="$(run negctl demo Safe)"; rc=$?
expect "negctl: dropping the tagged guard gives a named RED with a trace" 0 "$rc" '^PROVE-RED inv=Safe trace=yes$' "$o"
expect "negctl: the trace is shown" 0 "$rc" '^\[State 1\]' "$o"
expect "negctl: the working tree model is unchanged" "$before" "$(cksum < "$P/models/demo.qnt")"
o="$(FAKE_QUINT_BREAK=typecheck run negctl demo Safe)"; rc=$?
expect "negctl: a type error is not a RED" 1 "$rc" 'reason=red-was-load-error' "$o"
o="$(FAKE_QUINT_NAME=Other run negctl demo Safe)"; rc=$?
expect "negctl: a violation naming another invariant is not a RED of this one" 1 "$rc" 'reason=red-unproven' "$o"
o="$(FAKE_QUINT_VACUOUS=1 run negctl demo Safe)"; rc=$?
expect "negctl: a model that still holds without the guard is vacuous" 1 "$rc" 'reason=vacuous' "$o"
o="$(run negctl untagged Other)"; rc=$?
expect "negctl: an invariant with no tagged line fails" 1 "$rc" 'reason=no-negctl-tag' "$o"
o="$(run negctl demo Nope)"; rc=$?
expect "negctl: an undeclared invariant is refused" 2 "$rc" 'reason=unknown-invariant' "$o"

echo "== witness =="
o="$(run witness demo ReachA)"; rc=$?
expect "witness: a reachable state is reached" 0 "$rc" '^PROVE-WITNESS w=ReachA reached=yes steps=1$' "$o"
o="$(run witness nowit ReachB)"; rc=$?
expect "witness: an unreachable state fails (vacuity guard)" 1 "$rc" 'reason=unreachable' "$o"

echo "== parity =="
o="$(run parity demo)"; rc=$?
expect "parity: names missing from the model" 0 "$rc" '^PARITY missing-in-model: state:held event:release$' "$o"
expect "parity: actions missing from the sheet" 0 "$rc" '^PARITY missing-in-sheet: steal$' "$o"
o="$(run parity untagged)"; rc=$?
expect "parity: no linked sheet is advisory" 0 "$rc" '^PARITY none' "$o"

echo "== cmd tool =="
o="$(run check walk)"; rc=$?
expect "cmd: a repo command checks the model" 0 "$rc" '^PROVE-GREEN inv=Safe' "$o"
o="$(run negctl walk Safe)"; rc=$?
expect "cmd: negctl reaches a named RED through the repo command" 0 "$rc" '^PROVE-RED inv=Safe trace=yes$' "$o"

echo "== record =="
export KIT_LEDGER_DIR="$WORK/ledger"
o="$(run record demo --ledger --out "$WORK/demo-model.md")"; rc=$?
expect "record: every control passes" 0 "$rc" 'verdict=PASS red=2/2 witness=1/1' "$o"
rec="$(cat "$WORK/demo-model.md")"
expect "record: model grammar header and verdict" 0 0 '^## Model proof: demo \(quint, mode=simulate, max_steps=5\)$' "$rec"
expect "record: Model-verdict: PASS" 0 0 '^Model-verdict: PASS$' "$rec"
expect "record: binds blob recorded" 0 0 '^Binds: lib/demo.sh blob=[0-9a-f]{40}$' "$rec"
expect "record: simulate is disclosed as not a proof" 0 0 'not a proof' "$rec"
expect "record: ledger row is SHA-bound" 0 0 '\| PROVE \| demo \| tool=quint .*red=2/2 witness=1/1 .*\| sha=' \
  "$(cat "$KIT_LEDGER_DIR"/runs/*.log 2>/dev/null)"
run record walk --out "$WORK/walk-model.md" >/dev/null
# The code-proof patterns lib/gate/proof-ledger.sh reads (its negative-control and green-run greps).
for f in "$WORK/demo-model.md" "$WORK/walk-model.md"; do
  n="$(basename "$f")"; hit=""
  grep -qi 'NEGATIVE CONTROL' "$f" && hit="$hit NEGATIVE-CONTROL"
  grep -qE 'Exit:[[:space:]]*0' "$f" && hit="$hit Exit:0"
  grep -qiE '^[[:space:]]*Verdict:' "$f" && hit="$hit Verdict:"
  grep -qE 'Command:|Exit:' "$f" && hit="$hit Command:/Exit:"
  expect "record $n: no code-proof token proof-ledger.sh accepts${hit:+ (found$hit)}" 0 "${hit:+1}${hit:-0}"
done
o="$(FAKE_QUINT_BREAK=typecheck run record demo --out "$WORK/bad-model.md")"; rc=$?
expect "record: a failed control records Model-verdict: FAIL and exits 1" 1 "$rc" 'verdict=FAIL' "$o"
grep -q '^Model-verdict: FAIL$' "$WORK/bad-model.md" && ok "record: FAIL file says so" || bad "record: FAIL file says so"

echo "== negative control: break the RED classifier =="
if load_error_case "$RUNNER"; then ok "real runner rejects a load error as RED"; else bad "real runner rejects a load error as RED"; fi
M="$WORK/mut"; mkdir -p "$M/lib/prove"
for d in config gate ledger telemetry spec classify; do ln -s "$KIT_DIR/lib/$d" "$M/lib/$d"; done
sed 's/^is_red() {$/is_red() { [ "$RC" -ne 0 ] \&\& return 0;/' "$RUNNER" > "$M/lib/prove/run.sh"
if cmp -s "$RUNNER" "$M/lib/prove/run.sh"; then
  bad "negative control: the classifier mutation did not apply"
elif load_error_case "$M/lib/prove/run.sh"; then
  bad "negative control: an exit-code-only classifier still passed the load-error case (the case is vacuous)"
else
  ok "negative control: an exit-code-only classifier turns the load-error case RED"
fi

echo
echo "test-prove: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
