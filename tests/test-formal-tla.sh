#!/usr/bin/env bash
# test-formal-tla.sh -- lib/formal/tla.sh, the TLA+ check that /kit:verify runs for a repo that keeps
# models under specs/tla/ (the clean configs, the BUG negative controls, the conform command).
#
# Most cases run against a fake `everystate` on PATH (fast, no install, never skips). When a real
# everystate is on PATH too, the same fixture runs against it as a second proof. Load-bearing
# negative controls: a failing clean spec, a BUG control that unexpectedly passes (vacuous), a
# parse error and a wrong property that must never count as a refutation, a missing everystate that
# skips by default and fails closed with --require, and a failing conform command.
#
# Run: bash tests/test-formal-tla.sh   (exit 0 = all green)

set -uo pipefail
# Fence off the host operator kit.toml: a real operator file must not change what this suite asserts.
export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-no-operator.$$"
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export KIT_CONFIG_ROOT="$KIT_DIR"
TLA="$KIT_DIR/lib/formal/tla.sh"

PASS=0; FAIL=0; TOTAL=0
RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'
assert() { TOTAL=$((TOTAL+1)); if [ "$2" -eq 0 ]; then echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS+1)); else echo -e "  ${RED}FAIL${NC} $1 ${3:-}"; FAIL=$((FAIL+1)); fi; }
ok() { [ "$1" = "$2" ] && echo 0 || echo 1; }       # ok <got> <want>
has() { case "$1" in *"$2"*) echo 0 ;; *) echo 1 ;; esac; }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$TMPROOT"' EXIT
N=0
mkd() { N=$((N+1)); D="$TMPROOT/d$N"; mkdir -p "$D"; }

# --- the fake everystate ---
# STUB_CLEAN ok|fail          what a clean config does
# STUB_BUG refute|pass|parse|wrongname   what a control does (only the config named in STUB_TARGET when set)
# STUB_SLEEP n                seconds a clean config takes
STUBBIN="$TMPROOT/stub"; mkdir -p "$STUBBIN"
cat > "$STUBBIN/everystate" <<'STUB'
#!/bin/bash
if [ "${1:-}" = "-help" ]; then echo "everystate ${STUB_VERSION:-0.4.1} - a TLA+ model checker (stub)"; exit 0; fi
cfg=""
while [ $# -gt 0 ]; do case "$1" in -config) cfg="$2"; shift ;; esac; shift; done
prop="$(grep -E '^(INVARIANT|PROPERTY)[[:space:]]' "$cfg" | tail -n 1 | awk '{print $2}')"
case "$cfg" in
  bugs/*|*_Finding.cfg)
    mode="${STUB_BUG:-refute}"
    if [ -n "${STUB_TARGET:-}" ] && [ "$(basename "$cfg")" != "$STUB_TARGET" ]; then mode=refute; fi
    case "$mode" in
      refute) echo "{\"status\":\"invariant\",\"name\":\"$prop\",\"generated\":3,\"distinct\":3,\"trace\":[{\"action\":null,\"state\":{}},{\"action\":\"Step\",\"state\":{}}]}"; exit 12 ;;
      wrongname) echo '{"status":"invariant","name":"SomethingElse","generated":3,"distinct":3,"trace":[]}'; exit 12 ;;
      parse) echo '{"status":"parse-error"}'; exit 150 ;;
      pass) echo '{"status":"ok","generated":9,"distinct":4}'; exit 0 ;;
    esac ;;
  *)
    [ -n "${STUB_SLEEP:-}" ] && sleep "$STUB_SLEEP"
    if [ "${STUB_CLEAN:-ok}" = "fail" ]; then echo '{"status":"invariant","name":"Bounded","generated":3,"distinct":3,"trace":[]}'; exit 12; fi
    echo '{"status":"ok","generated":120,"distinct":40,"queue":0,"depth":4}'; exit 0 ;;
esac
STUB
chmod +x "$STUBBIN/everystate"

# --- the fixture repo: a counter that must stay at or under 3 ---
write_spec() {  # <dir>: specs/tla with one clean config and two controls
  mkdir -p "$1/specs/tla/bugs"
  cat > "$1/specs/tla/Counter.tla" <<'TLA'
---- MODULE Counter ----
EXTENDS Naturals
CONSTANT Bug
VARIABLE n
Limit == 3
Init == n = 0
Inc == n < Limit /\ n' = n + 1
Overflow == Bug = "overflow" /\ n < Limit + 2 /\ n' = n + 1
Jump == Bug = "jump" /\ n < Limit /\ n' = n + 2
Next == Inc \/ Overflow \/ Jump
Spec == Init /\ [][Next]_n
Bounded == n <= Limit
====
TLA
  printf 'SPECIFICATION Spec\nCONSTANTS\n  Bug = "none"\nCHECK_DEADLOCK FALSE\nINVARIANT Bounded\n' > "$1/specs/tla/Counter.cfg"
  printf 'SPECIFICATION Spec\nCONSTANTS\n  Bug = "overflow"\nCHECK_DEADLOCK FALSE\nINVARIANT Bounded\n' > "$1/specs/tla/bugs/Counter_BugOverflow.cfg"
  printf 'SPECIFICATION Spec\nCONSTANTS\n  Bug = "jump"\nCHECK_DEADLOCK FALSE\nINVARIANT Bounded\n' > "$1/specs/tla/bugs/Counter_BugJump.cfg"
}
mkrepo() {  # <dir>
  git init -q -b master "$1" 2>/dev/null
  write_spec "$1"
  git -C "$1" add -A; git -C "$1" -c user.email=t@example.invalid -c user.name=T -c commit.gpgsign=false commit -qm init
}
# conf <repo> <file> <body>: write a config file and commit it (a tracked, clean file is the only kind a conform_cmd runs from)
conf() { printf '%s\n' "$3" > "$1/$2"; git -C "$1" add "$2"; git -C "$1" -c user.email=t@example.invalid -c user.name=T -c commit.gpgsign=false commit -qm conf; }
# run <repo> [flags]: sets OUT and RC; the fake everystate is first on PATH
run() { OUT="$(PATH="$STUBBIN:$PATH" bash "$TLA" check --repo "$1" "${@:2}" 2>&1)"; RC=$?; }

echo "=== formal TLA+ check ==="

echo "-- usage --"
OUT="$(bash "$TLA" bogus 2>&1)"; RC=$?
assert "an unknown verb exits 2" "$(ok "$RC" 2)" "-- rc=$RC"
mkd; mkrepo "$D"; R="$D"
run "$R" --budget abc
assert "a non-numeric budget exits 2" "$(ok "$RC" 2)" "-- rc=$RC $OUT"
run "$R" --spec-dir ../x
assert "a spec dir that escapes the repo exits 2" "$(ok "$RC" 2)" "-- rc=$RC $OUT"
OUT="$(bash "$TLA" check --repo "$TMPROOT/nope" 2>&1)"; RC=$?
assert "a missing repo directory exits 2" "$(ok "$RC" 2)" "-- rc=$RC"

echo "-- no specs/tla: clean no-op --"
mkd; NR="$D"; git init -q -b master "$NR" 2>/dev/null
run "$NR"
assert "no specs/tla: exit 0" "$(ok "$RC" 0)" "-- rc=$RC $OUT"
assert "no specs/tla: one SKIP line" "$(has "$OUT" "SKIP")" "-- $OUT"
OUT="$(env PATH="/usr/bin:/bin" bash "$TLA" check --repo "$NR" --require 2>&1)"; RC=$?
assert "no specs/tla: exit 0 even with --require and no everystate" "$(ok "$RC" 0)" "-- rc=$RC $OUT"
mkd; PLAIN="$D"
run "$PLAIN"
assert "a plain directory that is not a git repo: exit 0" "$(ok "$RC" 0)" "-- rc=$RC $OUT"

echo "-- clean spec passes, every control refuted --"
run "$R"
assert "pass: exit 0" "$(ok "$RC" 0)" "-- rc=$RC $OUT"
assert "pass: the clean config is PASS" "$(has "$OUT" "PASS	Counter.cfg	states=120 distinct=40")" "-- $OUT"
assert "pass: both controls are RED" "$([ "$(printf '%s\n' "$OUT" | grep -c '^RED')" -eq 2 ] && echo 0 || echo 1)" "-- $OUT"
assert "pass: the refuted property is named" "$(has "$OUT" "refuted Bounded (invariant, exit 12")" "-- $OUT"
assert "pass: summary records timing and state counts" "$(has "$OUT" "SUMMARY	1 clean	2 controls	0 blocking	0 warnings")" "-- $OUT"
assert "pass: summary has states and distinct" "$(has "$OUT" "states=120 distinct=40")" "-- $OUT"
assert "pass: conform is reported as skipped, not silently absent" "$(has "$OUT" "SKIP	conform	no conform_cmd")" "-- $OUT"

echo "-- negative control 1: the clean spec fails --"
OUT="$(PATH="$STUBBIN:$PATH" STUB_CLEAN=fail bash "$TLA" check --repo "$R" 2>&1)"; RC=$?
assert "clean spec fails: exit 1" "$(ok "$RC" 1)" "-- rc=$RC"
assert "clean spec fails: FAIL names the config and the property" "$(has "$OUT" "FAIL	Counter.cfg	exit 12 (want 0): invariant Bounded")" "-- $OUT"

echo "-- negative control 2: a BUG control that does not fail --"
OUT="$(PATH="$STUBBIN:$PATH" STUB_BUG=pass STUB_TARGET=Counter_BugJump.cfg bash "$TLA" check --repo "$R" 2>&1)"; RC=$?
assert "a control that passes: exit 1" "$(ok "$RC" 1)" "-- rc=$RC"
assert "a control that passes: named as vacuous" "$(has "$OUT" "FAIL	bugs/Counter_BugJump.cfg")" "-- $OUT"
assert "a control that passes: says vacuous or broken" "$(has "$OUT" "the control is vacuous or broken")" "-- $OUT"
assert "a control that passes: the other control is still RED" "$(has "$OUT" "RED	bugs/Counter_BugOverflow.cfg")" "-- $OUT"
OUT="$(PATH="$STUBBIN:$PATH" STUB_BUG=parse bash "$TLA" check --repo "$R" 2>&1)"; RC=$?
assert "a parse error is never a refutation: exit 1" "$(ok "$RC" 1)" "-- rc=$RC"
assert "a parse error is never a refutation: 2 FAIL rows" "$([ "$(printf '%s\n' "$OUT" | grep -c '^FAIL')" -eq 2 ] && echo 0 || echo 1)" "-- $OUT"
OUT="$(PATH="$STUBBIN:$PATH" STUB_BUG=wrongname bash "$TLA" check --repo "$R" 2>&1)"; RC=$?
assert "a refutation of a different property does not count: exit 1" "$(ok "$RC" 1)" "-- rc=$RC"
mkd; NOP="$D"; mkrepo "$NOP"; printf 'SPECIFICATION Spec\nCONSTANTS\n  Bug = "jump"\nCHECK_DEADLOCK FALSE\n' > "$NOP/specs/tla/bugs/Counter_BugJump.cfg"
run "$NOP"
assert "a control that names no property fails: exit 1" "$(ok "$RC" 1)" "-- rc=$RC"
assert "a control that names no property: says so" "$(has "$OUT" "must name the INVARIANT or PROPERTY")" "-- $OUT"

echo "-- negative control 3: everystate missing --"
OUT="$(env PATH="/usr/bin:/bin" bash "$TLA" check --repo "$R" 2>&1)"; RC=$?
assert "everystate really absent from the minimal test PATH" "$(PATH=/usr/bin:/bin command -v everystate >/dev/null 2>&1 && echo 1 || echo 0)"
assert "missing everystate, no --require: exit 0 (skip)" "$(ok "$RC" 0)" "-- rc=$RC $OUT"
assert "missing everystate: SKIP row" "$(has "$OUT" "SKIP	specs/tla	everystate not installed")" "-- $OUT"
assert "missing everystate: install hint printed" "$(has "$OUT" "npm install -g everystate@0.4.1")" "-- $OUT"
OUT="$(env PATH="/usr/bin:/bin" bash "$TLA" check --repo "$R" --require 2>&1)"; RC=$?
assert "missing everystate WITH --require: exit 2 (fails closed)" "$(ok "$RC" 2)" "-- rc=$RC $OUT"
assert "missing everystate WITH --require: FAIL row" "$(has "$OUT" "FAIL	specs/tla	everystate missing")" "-- $OUT"
mkd; CR="$D"; mkrepo "$CR"; printf '[verify.tla]\nrequire = true\n' > "$CR/.kit.toml"
OUT="$(env PATH="/usr/bin:/bin" bash "$TLA" check --repo "$CR" 2>&1)"; RC=$?
assert "require = true in .kit.toml also fails closed: exit 2" "$(ok "$RC" 2)" "-- rc=$RC $OUT"

echo "-- budget --"
OUT="$(PATH="$STUBBIN:$PATH" STUB_SLEEP=1 bash "$TLA" check --repo "$R" --budget 0.2 2>&1)"; RC=$?
assert "over budget: WARN, exit 0" "$([ "$RC" -eq 0 ] && has "$OUT" "WARN	budget	clean configs took" || echo 1)" "-- rc=$RC $OUT"
OUT="$(PATH="$STUBBIN:$PATH" STUB_SLEEP=1 bash "$TLA" check --repo "$R" --budget 0.2 --strict 2>&1)"; RC=$?
assert "over budget with --strict: exit 1" "$(ok "$RC" 1)" "-- rc=$RC"
OUT="$(PATH="$STUBBIN:$PATH" STUB_SLEEP=1 bash "$TLA" check --repo "$R" --budget 30 2>&1)"; RC=$?
assert "inside a wide budget: no WARN" "$([ "$RC" -eq 0 ] && [ "$(printf '%s\n' "$OUT" | grep -c '^WARN')" -eq 0 ] && echo 0 || echo 1)" "-- rc=$RC $OUT"
mkd; CB="$D"; mkrepo "$CB"; printf '[verify.tla]\nbudget_seconds = "0.2"\n' > "$CB/.kit.toml"
OUT="$(PATH="$STUBBIN:$PATH" STUB_SLEEP=1 bash "$TLA" check --repo "$CB" 2>&1)"; RC=$?
assert "budget_seconds read from .kit.toml [verify.tla]" "$(has "$OUT" "over the 0.2s budget")" "-- $OUT"

echo "-- too few controls, wrong version --"
mkd; ONE="$D"; mkrepo "$ONE"; mv "$ONE/specs/tla/bugs/Counter_BugJump.cfg" "$TMPROOT/spare.cfg"
run "$ONE"
assert "one control: WARN, exit 0" "$([ "$RC" -eq 0 ] && has "$OUT" "WARN	controls	1 negative controls" || echo 1)" "-- rc=$RC $OUT"
run "$ONE" --strict
assert "one control with --strict: exit 1" "$(ok "$RC" 1)" "-- rc=$RC"
OUT="$(PATH="$STUBBIN:$PATH" STUB_VERSION=0.9.9 bash "$TLA" check --repo "$R" 2>&1)"; RC=$?
assert "another everystate version: WARN, exit 0" "$([ "$RC" -eq 0 ] && has "$OUT" "validated on 0.4.1" || echo 1)" "-- rc=$RC $OUT"
mkd; NOCFG="$D"; mkrepo "$NOCFG"; rm -f "$NOCFG/specs/tla/Counter.cfg"
run "$NOCFG"
assert "no clean config: exit 1" "$([ "$RC" -eq 1 ] && has "$OUT" "no clean .cfg found" || echo 1)" "-- rc=$RC $OUT"
mkd; OR="$D"; mkrepo "$OR"; cp "$OR/specs/tla/Counter.cfg" "$OR/specs/tla/Ghost.cfg"
run "$OR"
assert "a config with no matching .tla: exit 1" "$([ "$RC" -eq 1 ] && has "$OUT" "FAIL	Ghost.cfg	no matching .tla" || echo 1)" "-- rc=$RC $OUT"
mkd; FD="$D"; mkrepo "$FD"; cp "$FD/specs/tla/bugs/Counter_BugJump.cfg" "$FD/specs/tla/Counter_Finding.cfg"
run "$FD"
assert "a *_Finding.cfg runs as a control, not as a clean config" "$([ "$RC" -eq 0 ] && has "$OUT" "RED	Counter_Finding.cfg" || echo 1)" "-- rc=$RC $OUT"

echo "-- conform command --"
run "$R" --conform-cmd true
assert "conform_cmd true: PASS row, exit 0" "$([ "$RC" -eq 0 ] && has "$OUT" "PASS	conform	true" || echo 1)" "-- rc=$RC $OUT"
run "$R" --conform-cmd false
assert "conform_cmd false: exit 1" "$(ok "$RC" 1)" "-- rc=$RC"
assert "conform_cmd false: FAIL row" "$(has "$OUT" "FAIL	conform	'false' exited 1")" "-- $OUT"
run "$R" --conform-cmd 'true; echo x'
assert "a compound conform_cmd exits 2 and never runs" "$(ok "$RC" 2)" "-- rc=$RC $OUT"
run "$R" --conform-cmd 'true $(id)'
assert "a \$( ) conform_cmd exits 2" "$(ok "$RC" 2)" "-- rc=$RC $OUT"
run "$R" --no-conform
assert "--no-conform: SKIP row, exit 0" "$([ "$RC" -eq 0 ] && has "$OUT" "SKIP	conform	--no-conform" || echo 1)" "-- rc=$RC $OUT"
mkd; CC="$D"; mkrepo "$CC"; conf "$CC" .kit.toml '[verify.tla]
conform_cmd = "false"'
run "$CC"
assert "conform_cmd read from a committed .kit.toml [verify.tla] (fails closed)" "$(ok "$RC" 1)" "-- rc=$RC $OUT"
assert "conform_cmd from config: FAIL row names the command" "$(has "$OUT" "FAIL	conform	'false' exited 1")" "-- $OUT"
run "$CC" --conform-cmd true
assert "a --conform-cmd flag wins over the config" "$(ok "$RC" 0)" "-- rc=$RC $OUT"
run "$CC" --no-conform
assert "--no-conform wins over the config" "$(ok "$RC" 0)" "-- rc=$RC $OUT"
mkd; CD="$D"; mkrepo "$CD"; conf "$CD" kit.toml '[dev.verify.tla]
conform_cmd = "false"'
run "$CD"
assert "conform_cmd read from committed kit.toml [dev.verify.tla]" "$(ok "$RC" 1)" "-- rc=$RC $OUT"
mkd; CU="$D"; mkrepo "$CU"; conf "$CU" kit.toml '[verify.tla]
conform_cmd = "false"'
run "$CU"
assert "conform_cmd read from committed kit.toml [verify.tla] (the unprefixed spelling)" "$(ok "$RC" 1)" "-- rc=$RC $OUT"
mkd; CB2="$D"; mkrepo "$CB2"; conf "$CB2" kit.toml '[verify.tla]
budget_seconds = "0.2"'
OUT="$(PATH="$STUBBIN:$PATH" STUB_SLEEP=1 bash "$TLA" check --repo "$CB2" 2>&1)"; RC=$?
assert "budget_seconds read from kit.toml [verify.tla]" "$(has "$OUT" "over the 0.2s budget")" "-- $OUT"
mkd; CG="$D"; mkrepo "$CG"; printf '[verify.tla]\nconform_cmd = "touch conform-ran"\n' > "$CG/.kit.toml"
run "$CG"
assert "an uncommitted conform_cmd is a FAIL (exit 1)" "$(ok "$RC" 1)" "-- rc=$RC $OUT"
assert "an uncommitted conform_cmd: FAIL row says why" "$(has "$OUT" "is not committed or has local edits")" "-- $OUT"
assert "an uncommitted conform_cmd never runs" "$([ ! -e "$CG/conform-ran" ] && echo 0 || echo 1)"
run "$CG" --conform-cmd 'touch conform-ran'
assert "--conform-cmd runs an uncommitted command on purpose" "$([ "$RC" -eq 0 ] && [ -e "$CG/conform-ran" ] && echo 0 || echo 1)" "-- rc=$RC $OUT"
mkd; CW="$D"; mkrepo "$CW"; conf "$CW" .kit.toml '[verify.tla]
conform_cmd = "true"'; printf '\n# edited\n' >> "$CW/.kit.toml"
run "$CW"
assert "a committed conform_cmd with a local edit to the file is a FAIL" "$(ok "$RC" 1)" "-- rc=$RC $OUT"
mkd; CE="$D"; mkrepo "$CE"; : > "$CE/marker-at-root"
run "$CE" --conform-cmd 'test -f marker-at-root'
assert "conform_cmd runs from the repo root" "$(ok "$RC" 0)" "-- rc=$RC $OUT"
run "$R"
assert "the check writes nothing in the repo (git status is clean)" "$([ -z "$(git -C "$R" status --porcelain)" ] && echo 0 || echo 1)" "-- $(git -C "$R" status --porcelain)"

echo "-- real everystate (when installed) --"
if command -v everystate >/dev/null 2>&1; then
  mkd; L="$D"; mkrepo "$L"
  OUT="$(bash "$TLA" check --repo "$L" 2>&1)"; RC=$?
  assert "live: clean spec passes and both controls are refuted: exit 0" "$(ok "$RC" 0)" "-- rc=$RC $OUT"
  assert "live: the clean config reports real state counts" "$(has "$OUT" "PASS	Counter.cfg	states=")" "-- $OUT"
  assert "live: the check writes nothing in the repo" "$([ -z "$(git -C "$L" status --porcelain)" ] && echo 0 || echo 1)" "-- $(git -C "$L" status --porcelain)"
  assert "live: both controls RED on Bounded" "$([ "$(printf '%s\n' "$OUT" | grep -c 'refuted Bounded (invariant, exit 12')" -eq 2 ] && echo 0 || echo 1)" "-- $OUT"
  sed -i.bak 's/Bug = "overflow"/Bug = "none"/' "$L/specs/tla/bugs/Counter_BugOverflow.cfg"; rm -f "$L/specs/tla/bugs/Counter_BugOverflow.cfg.bak"
  OUT="$(bash "$TLA" check --repo "$L" 2>&1)"; RC=$?
  assert "live negative control: a control that no longer fails is caught (exit 1)" "$([ "$RC" -eq 1 ] && has "$OUT" "FAIL	bugs/Counter_BugOverflow.cfg" || echo 1)" "-- rc=$RC $OUT"
  mkd; L2="$D"; mkrepo "$L2"
  sed -i.bak 's/Bug = "none"/Bug = "overflow"/' "$L2/specs/tla/Counter.cfg"; rm -f "$L2/specs/tla/Counter.cfg.bak"
  OUT="$(bash "$TLA" check --repo "$L2" 2>&1)"; RC=$?
  assert "live negative control: a clean spec with a real bug fails (exit 1)" "$([ "$RC" -eq 1 ] && has "$OUT" "FAIL	Counter.cfg	exit 12" || echo 1)" "-- rc=$RC $OUT"
else
  echo "  (everystate is not installed here: the live cases are skipped; the stubbed cases above still ran)"
fi

echo "-- wiring: both commands call the runner --"
grep -q 'lib/formal/tla.sh' "$KIT_DIR/commands/verify.md"; assert "commands/verify.md runs lib/formal/tla.sh" "$?"
grep -q 'specs/tla' "$KIT_DIR/commands/design.md"; assert "commands/design.md names specs/tla" "$?"
grep -qi 'trivial CRUD' "$KIT_DIR/commands/design.md"; assert "commands/design.md excludes trivial CRUD and pure UI" "$?"
grep -qi 'pure UI' "$KIT_DIR/commands/design.md"; assert "commands/design.md excludes pure UI" "$?"
mkd; sed 's#lib/formal/tla\.sh#lib/formal/gone.sh#g' "$KIT_DIR/commands/verify.md" > "$D/verify.md"
grep -q 'lib/formal/tla.sh' "$D/verify.md"; assert "negative control: a verify.md without the call is caught" "$([ $? -ne 0 ] && echo 0 || echo 1)"

echo
echo "Results: $PASS passed, $FAIL failed, $TOTAL total"
[ "$FAIL" -eq 0 ]
