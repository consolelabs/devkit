#!/usr/bin/env bash
# test-gate-key-shape.sh -- a gate key written in a TOML form the line reader cannot read must not
# be ignored. Valid TOML such as `[dev]` + `gate.proof_of_done = true` used to read as unset, so a
# gate the project meant to turn on stayed off without a word. gate-policy.sh now refuses such a
# file loudly: the gate resolves ON and stderr names the file and the key. The plain shapes keep
# their meaning, and an odd form of one key does not touch another key.
# modules under test: lib/gate/gate-policy.sh lib/config/kit-config.sh
set -uo pipefail
KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit-gate-shape.XXXXXX")" || exit 1; trap 'rm -rf "$TMP"' EXIT
# Pin both outer layers: an empty kit root (every key resolves to the code default) and no operator.
mkdir -p "$TMP/root" "$TMP/no-operator"
export KIT_CONFIG_ROOT="$TMP/root" KIT_CONFIG_OPERATOR="$TMP/no-operator"
POLICY="$KIT_DIR/lib/gate/gate-policy.sh"
fails=0
pass(){ echo "PASS $*"; }
fail(){ echo "FAIL $*"; fails=$((fails+1)); }
gitc() { git -C "$1" init -q -b main 2>/dev/null; git -C "$1" config user.email t@t; git -C "$1" config user.name t; }

# proj <name> <file> <toml text> -- a repo that commits exactly this file; prints the repo path.
proj() {
  local d="$TMP/$1"; rm -rf "$d"; mkdir -p "$d"; gitc "$d"
  printf '%b\n' "$3" > "$d/$2"
  git -C "$d" add -A; git -C "$d" commit -qm base
  printf '%s\n' "$d"
}
# on <label> <repo> <key> [extra args] -- expect ON (exit 0) and a stderr line naming the key.
loud_on() {
  local label="$1" d="$2" key="$3"; shift 3
  err="$(bash "$POLICY" enabled "$key" "$d" "$@" 2>&1 >/dev/null)"; rc=$?
  if [ "$rc" -eq 0 ] && printf '%s' "$err" | grep -q "cannot be read" && printf '%s' "$err" | grep -q "$key"; then
    pass "$label: ON, and stderr names the key"
  else
    fail "$label: rc=$rc stderr=[$err]"
  fi
}
# quiet <label> <repo> <key> <want-rc> -- expect <want-rc> and no 'cannot be read' on stderr.
quiet() {
  local label="$1" d="$2" key="$3" want="$4"
  err="$(bash "$POLICY" enabled "$key" "$d" 2>&1 >/dev/null)"; rc=$?
  if [ "$rc" -eq "$want" ] && ! printf '%s' "$err" | grep -q "cannot be read"; then
    pass "$label: exit $want, quiet"
  else
    fail "$label: rc=$rc (want $want) stderr=[$err]"
  fi
}

echo "== odd forms of a project key refuse loudly (gate ON) =="
N=0
while IFS='|' read -r file label toml; do
  N=$((N+1)); d="$(proj "odd-$N" "$file" "$toml")"
  loud_on "$file: $label" "$d" proof_of_done
done <<'ODD'
kit.toml|[dev] then a dotted gate key|[dev]\ngate.proof_of_done = true
kit.toml|[dev] then an inline gate table|[dev]\ngate = { proof_of_done = true }
kit.toml|top-level dev inline table|dev = { gate = { proof_of_done = true } }
kit.toml|top-level dotted key|dev.gate.proof_of_done = true
kit.toml|quoted header ["dev".gate]|["dev".gate]\nproof_of_done = true
kit.toml|quoted key in the table|[dev.gate]\n"proof_of_done" = true
kit.toml|a string where a boolean belongs|[dev.gate]\nproof_of_done = "true"
kit.toml|a nested element alone on its line before the key|[dev.gate]\nx = [\n  [1]\n]\nproof_of_done = true
kit.toml|a repeated key|[dev.gate]\nproof_of_done = true\nproof_of_done = false
kit.toml|the key as a sub-table|[dev.gate.proof_of_done]\nx = 1
.kit.toml|dotted gate key|gate.proof_of_done = true
.kit.toml|inline gate table|gate = { proof_of_done = true }
.kit.toml|quoted header ["gate"]|["gate"]\nproof_of_done = true
kit.toml|an inline table spanning lines (TOML 1.1)|[dev.gate]\nopts = {\n  proof_of_done = false\n}
kit.toml|an escaped header|["d\\u0065v".gate]\nproof_of_done = true
kit.toml|an escaped key under [dev]|[dev]\n"g\\u0061te".proof_of_done = true
ODD

d="$(proj odd-line kit.toml '[repo]\nprofile = "x"\n[dev]\ngate.proof_of_done = true')"
err="$(bash "$POLICY" enabled proof_of_done "$d" 2>&1 >/dev/null)"
printf '%s' "$err" | grep -q "kit.toml line 4 " && pass "the message names the file and the offending line" || fail "no line number: [$err]"

echo "== an odd form meant as false does not switch a gate off; it stays ON loudly =="
OPON="$TMP/operator-on"; mkdir -p "$OPON"; printf '[gate]\nproof_of_done = true\n' > "$OPON/kit.toml"
d="$(proj odd-false kit.toml '[dev]\ngate.proof_of_done = false')"
err="$(KIT_CONFIG_OPERATOR="$OPON" bash "$POLICY" enabled proof_of_done "$d" 2>&1 >/dev/null)"; rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$err" | grep -q "cannot be read" && pass "odd false over an operator true: ON, loud" || fail "odd false: rc=$rc stderr=[$err]"

echo "== the operator and kit-root layers are checked too =="
OPODD="$TMP/operator-odd"; mkdir -p "$OPODD"; printf 'gate.lane_gates = true\n' > "$OPODD/kit.toml"
d="$(proj plain-none kit.toml '[repo]\nprofile = "x"')"
err="$(KIT_CONFIG_OPERATOR="$OPODD" bash "$POLICY" enabled lane_gates "$d" 2>&1 >/dev/null)"; rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$err" | grep -q "cannot be read" && pass "operator dotted gate key: ON, loud" || fail "operator odd: rc=$rc stderr=[$err]"
RODD="$TMP/root-odd"; mkdir -p "$RODD"; printf '["gate"]\ncommit_format = true\n' > "$RODD/kit.toml"
err="$(KIT_CONFIG_ROOT="$RODD" bash "$POLICY" enabled commit_format "$d" 2>&1 >/dev/null)"; rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$err" | grep -q "cannot be read" && pass "kit-root quoted header: ON, loud" || fail "root odd: rc=$rc stderr=[$err]"

echo "== --at <base> reads the base copy with the same rule =="
d="$(proj at-odd kit.toml '[dev]\ngate.proof_of_done = true')"
loud_on "--at base with a dotted gate key" "$d" proof_of_done --at HEAD

echo "== negative controls: plain shapes keep their meaning =="
quiet "no config at all" "$(proj none-at-all README.md 'hi')" proof_of_done 1
quiet "plain [dev.gate] true" "$(proj plain-on kit.toml '[dev.gate]\nproof_of_done = true   # on')" proof_of_done 0
quiet "plain [dev.gate] false, committed" "$(proj plain-off kit.toml '[dev.gate]\nproof_of_done=false')" proof_of_done 1
quiet "legacy [gate] with [[gate.hard_path_exempt]] beside it" "$(proj legacy-aot .kit.toml '[gate]\nproof_of_done = false\n\n[[gate.hard_path_exempt]]\npaths = [\n  "lib/x/",\n]\nreason = "a sibling table"')" proof_of_done 1
quiet "an odd form of another key leaves this key alone" "$(proj other-key kit.toml '[dev]\ngate.lane_gates = true\n[dev.gate]\nproof_of_done = false')" proof_of_done 1
quiet "a quoted header in an unrelated table" "$(proj quoted-elsewhere kit.toml '[repo.labels."good first issue"]\ncolor = "red"\n[dev.gate]\nproof_of_done = false')" proof_of_done 1
quiet "an escaped key in an unrelated table" "$(proj escaped-elsewhere kit.toml '[repo]\n"k\\x" = 2\n[dev.gate]\nproof_of_done = false')" proof_of_done 1
quiet "a one-line inline table in the gate table" "$(proj inline-one kit.toml '[dev.gate]\nopts = { a = 1 }\nproof_of_done = false')" proof_of_done 1
quiet "a default-on key with no config" "$(proj none-default README.md 'hi')" board_row_gate 0
quiet "multi-line strings, nested arrays and comments elsewhere" "$(proj elsewhere kit.toml '# ghi chú: cài đặt\n[repo]\ndoor_paths = [\n  "hooks/",\n]\n[dev.lanes]\nmatrix = [\n  ["a", "b"],\n  [1]\n]\nnote = """\n[x]\n"""\n[dev.gate]\nproof_of_done = true')" proof_of_done 0

echo "---"
[ "$fails" -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "FAILS: $fails"; exit 1; }
