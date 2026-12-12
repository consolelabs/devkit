#!/usr/bin/env bash
# run.sh -- the opt-in formal model check runner. ADVISORY: no hook and no gate reads it.
#
# The kit ships this runner, never a checker. A repo that declares a model in its config
# gets one command per step of a model proof: check it, show it can fail, show its good
# states are reachable, and record all three bound to a commit. The prover itself (Quint,
# or any repo command) is installed by the adopter; this script never installs anything.
#
# Config (a consumer's .kit.toml; devkit's own kit.toml uses [dev.prove] / [dev.prove.<id>]):
#   [prove]          enabled = true            budget_seconds = "120"
#   [prove.<id>]     tool = "quint" | "cmd"    file = "models/<id>.qnt"
#                    invariants = "A,B"        witnesses = "W1,W2"     binds = "lib/x.sh"
#                    mode = "simulate" | "verify"   max_steps = "12"   max_samples = "10000"
#                    sheet = "<docs/SYSTEM-DESIGN.md state sheet id>"   (parity, optional)
#                    command = "..."           (cmd only; it reads $PROVE_MODEL, $PROVE_INVARIANT,
#                                               $PROVE_MAX_STEPS and must print Quint's grammar)
#
# Verbs:
#   detect [tool]           which provers are on PATH (quint java tlc apalache-mc lake)
#   check <id>              all invariants hold            -> PROVE-GREEN inv=... mode=... max_steps=...
#   negctl <id> <Inv>       drop the `@negctl:<Inv>` line in a temp copy; the checker must
#                           find a real violation of <Inv> with a trace -> PROVE-RED inv=<Inv> trace=yes
#   witness <id> <W>        check not(W); a trace must reach W -> PROVE-WITNESS w=<W> reached=yes steps=N
#   parity <id>             state sheet names vs model text (warning only, always exit 0)
#   record <id> [--ledger] [--out <file>]
#                           run every control, write the model-proof block, and append a
#                           `| PROVE |` row to the run ledger when it exists or --ledger is given
#
# Fails closed on an opted-in model: a missing tool, a timeout, a parse or type error, or a
# disabled module is a non-zero exit, never a green skip.
# Exit: 0 pass, 1 the check ran and failed, 2 the check could not run, 64 usage.
#
# The record uses its own grammar (Model-verdict:, Model-result:, MODEL CONTROL) and never the
# code-proof tokens lib/gate/proof-ledger.sh accepts, so a model proof can never stand in for a
# code proof.

set -euo pipefail

PROVE_SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_ROOT="$(cd "$PROVE_SELF/.." && pwd)"
ROOT="${KIT_PROJECT_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
export KIT_PROJECT_ROOT="$ROOT"
# shellcheck source=lib/config/kit-config.sh
. "$LIB_ROOT/config/kit-config.sh"

PROVE_TOOLS="quint java tlc apalache-mc lake"
RC=0
OUT=""
TMPD=""

cleanup() { if [ -n "$TMPD" ]; then rm -rf "$TMPD"; fi; }
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM

fail() {  # <exit> <k=v ...>
  local code="$1"; shift
  echo "PROVE-FAIL $*"
  exit "$code"
}

usage() {
  echo "usage: run.sh {detect [tool]|check <id>|negctl <id> <Inv>|witness <id> <W>|parity <id>|record <id> [--ledger] [--out <file>]}" >&2
  exit 64
}

cfg() { kit_config_get "prove.$ID.$1" "${2:-}"; }

in_list() {  # <name> <comma list>
  case ",$(printf '%s' "$2" | tr -d ' ')," in *",$1,"*) return 0 ;; esac
  return 1
}

# --- config -----------------------------------------------------------------

load_cfg() {
  ID="${1:-}"
  case "$ID" in ''|*[!A-Za-z0-9_-]*) usage ;; esac
  [ "$(kit_config_get prove.enabled false)" = true ] \
    || fail 2 "reason=disabled id=$ID (set enabled = true under [prove])"
  TOOL="$(cfg tool)"
  [ -n "$TOOL" ] || fail 2 "reason=no-model id=$ID (no [prove.$ID] table)"
  FILE="$(cfg file)"; MODE="$(cfg mode simulate)"; STEPS="$(cfg max_steps 12)"
  SAMPLES="$(cfg max_samples 10000)"; INVS="$(cfg invariants | tr -d ' ')"; WITS="$(cfg witnesses | tr -d ' ')"
  BUDGET="$(cfg budget_seconds "$(kit_config_get prove.budget_seconds 120)")"
  case "$TOOL" in quint|cmd) ;; *) fail 2 "reason=unsupported-tool tool=$TOOL" ;; esac
  case "$MODE" in simulate|verify) ;; *) fail 2 "reason=bad-mode mode=$MODE" ;; esac
  case "$STEPS$SAMPLES$BUDGET" in ''|*[!0-9]*) fail 2 "reason=bad-number (max_steps, max_samples, budget_seconds)" ;; esac
  [ -n "$INVS" ] || fail 2 "reason=no-invariants id=$ID"
  [ -n "$FILE" ] && [ -f "$ROOT/$FILE" ] || fail 2 "reason=model-missing file=$FILE"
}

need_tool() {
  if [ "$TOOL" = quint ]; then
    command -v quint >/dev/null 2>&1 || fail 2 "reason=tool-missing tool=quint (install it; the kit never does)"
  else
    CMD="$(cfg command)"
    [ -n "$CMD" ] || fail 2 "reason=no-command id=$ID"
  fi
}

# --- running the prover -----------------------------------------------------

# _budget <secs> <cmd...>: run in its own process group, kill the group at the budget (exit 124).
_budget() {
  local secs="$1"; shift
  perl -e '
    my $s = shift; my $pid = fork(); exit 125 unless defined $pid;
    if (!$pid) { setpgrp(0, 0); exec { $ARGV[0] } @ARGV; exit 127 }
    $SIG{ALRM} = sub { kill "TERM", -$pid; select(undef, undef, undef, 0.3); kill "KILL", -$pid; exit 124 };
    alarm $s; waitpid($pid, 0); alarm 0;
    exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
  ' "$secs" "$@"
}

# run_tool <model> <invariant-expr>... : one expr goes as --invariant, several as --invariants.
run_tool() {
  local model="$1"; shift
  [ -n "$TMPD" ] || { TMPD="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 2; }
  OUT="$TMPD/out.txt"
  local -a argv
  if [ "$TOOL" = quint ]; then
    if [ "$MODE" = verify ]; then argv=(quint verify "$model" "--max-steps=$STEPS")
    else argv=(quint run "$model" "--max-steps=$STEPS" "--max-samples=$SAMPLES"); fi
    if [ "$#" -eq 1 ]; then argv+=("--invariant=$1"); else argv+=(--invariants "$@"); fi
  else
    argv=(env "PROVE_MODEL=$model" "PROVE_INVARIANT=$(IFS=,; printf '%s' "$*")" "PROVE_MAX_STEPS=$STEPS" bash -c "$CMD")
  fi
  RC=0
  ( cd "$ROOT" && _budget "$BUDGET" "${argv[@]}" ) > "$OUT" 2>&1 || RC=$?
  if [ "$RC" -eq 124 ]; then fail 2 "reason=timeout budget_seconds=$BUDGET"; fi
  if [ "$RC" -eq 127 ]; then fail 2 "reason=tool-missing tool=$TOOL"; fi
}

# A parse, type or argument error turns every check red; it proves nothing.
is_error() { grep -qE 'parsing failed|typechecking failed|Argument error|\[QNT[0-9]+\]|Error \[QNT' "$OUT"; }

# names <name>: after the `[violation]` line, a line names <name> as a whole word.
names() {
  env LC_ALL=C awk -v n="$1" '
    /\[violation\]/ { s = 1; next }
    s { i = index($0, n)
        if (i) { b = (i > 1) ? substr($0, i - 1, 1) : ""; a = substr($0, i + length(n), 1)
                 if (b !~ /[A-Za-z0-9_]/ && a !~ /[A-Za-z0-9_]/) { found = 1; exit } } }
    END { exit found ? 0 : 1 }
  ' "$OUT"
}

# is_red <name>: a real violation of <name> with a trace. Exit code alone never decides:
# Quint exits 1 for a violation and for a parse error alike.
is_red() {
  [ "$RC" -ne 0 ] || return 1
  is_error && return 1
  grep -qF '[violation]' "$OUT" && grep -qF '[State 0]' "$OUT" && names "$1"
}

trace_steps() { sed -n 's/^\[State \([0-9]*\)\].*/\1/p' "$OUT" | sort -n | tail -1; }
show_trace()  { grep -E '^\[State [0-9]+\]|\[violation\]' "$OUT" | head -20 || true; }
show_tail()   { tail -8 "$OUT"; }

# --- verbs ------------------------------------------------------------------

cmd_detect() {
  local t miss=0
  for t in ${1:-$PROVE_TOOLS}; do
    if command -v "$t" >/dev/null 2>&1; then echo "found $t"; else echo "missing $t"; miss=1; fi
  done
  [ -z "${1:-}" ] || return "$miss"
}

cmd_check() {
  load_cfg "${1:-}"; need_tool
  local -a list; IFS=',' read -r -a list <<< "$INVS"
  run_tool "$ROOT/$FILE" "${list[@]}"
  if [ "$RC" -eq 0 ] && ! is_error; then
    echo "PROVE-GREEN inv=$INVS mode=$MODE max_steps=$STEPS"
    return 0
  fi
  show_tail
  if is_error; then fail 1 "reason=model-error id=$ID"; fi
  fail 1 "reason=violation id=$ID"
}

cmd_negctl() {
  load_cfg "${1:-}"; need_tool
  local inv="${2:-}"
  [ -n "$inv" ] || usage
  in_list "$inv" "$INVS" || fail 2 "reason=unknown-invariant inv=$inv"
  TMPD="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 2
  local copy; copy="$TMPD/$(basename "$FILE")"
  # The working tree is never touched: the mutation lives only in this temp copy.
  env LC_ALL=C awk -v tag="@negctl:$inv" '
    { i = index($0, tag); a = substr($0, i + length(tag), 1)
      if (i && a !~ /[A-Za-z0-9_]/) { n++; next } print }
    END { exit n ? 0 : 1 }
  ' "$ROOT/$FILE" > "$copy" || fail 1 "reason=no-negctl-tag inv=$inv (tag the guard line with // @negctl:$inv)"
  cmp -s "$ROOT/$FILE" "$copy" && fail 1 "reason=copy-unchanged inv=$inv"
  run_tool "$copy" "$inv"
  if is_red "$inv"; then
    echo "PROVE-RED inv=$inv trace=yes"
    show_trace
    return 0
  fi
  show_tail
  if [ "$RC" -eq 0 ]; then fail 1 "reason=vacuous inv=$inv (the guard was dropped and the model still holds)"; fi
  if is_error; then fail 1 "reason=red-was-load-error inv=$inv (a parse or type error is not a counterexample)"; fi
  fail 1 "reason=red-unproven inv=$inv (no violation trace naming $inv)"
}

cmd_witness() {
  load_cfg "${1:-}"; need_tool
  local w="${2:-}"
  [ -n "$w" ] || usage
  in_list "$w" "$WITS" || fail 2 "reason=unknown-witness w=$w"
  run_tool "$ROOT/$FILE" "not($w)"
  if is_red "$w"; then
    echo "PROVE-WITNESS w=$w reached=yes steps=$(trace_steps)"
    show_trace
    return 0
  fi
  show_tail
  fail 1 "reason=unreachable w=$w (no trace reached it within max_steps=$STEPS)"
}

# Sheet names: `{name: X` under states and single-word `event: X` under transitions.
sheet_names() {  # <doc> <sheet id>
  awk -v id="$2" '
    /^```/ { inb = !inb; on = 0; next }
    inb && $0 ~ "^id:[[:space:]]*" id "[[:space:]]*$" { on = 1; next }
    on && match($0, /name:[[:space:]]*[A-Za-z_][A-Za-z0-9_-]*/) { v = substr($0, RSTART, RLENGTH); sub(/name:[[:space:]]*/, "", v); print "state " v }
    on && match($0, /event:[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*[,}]/) { v = substr($0, RSTART, RLENGTH); sub(/event:[[:space:]]*/, "", v); sub(/[[:space:]]*[,}]$/, "", v); print "event " v }
  ' "$1"
}

cmd_parity() {
  load_cfg "${1:-}"
  local sheet doc kind name miss_m="" miss_s="" actions a
  sheet="$(cfg sheet)"; doc="$ROOT/docs/SYSTEM-DESIGN.md"
  if [ -z "$sheet" ] || [ ! -f "$doc" ]; then
    echo "PARITY none: no state sheet linked for $ID (advisory)"; return 0
  fi
  local names; names="$(sheet_names "$doc" "$sheet")"
  if [ -z "$names" ]; then echo "PARITY warn: sheet '$sheet' not found or empty in docs/SYSTEM-DESIGN.md"; return 0; fi
  while read -r kind name; do
    grep -qE "(^|[^A-Za-z0-9_])$name([^A-Za-z0-9_]|$)" "$ROOT/$FILE" || miss_m="$miss_m $kind:$name"
  done <<< "$names"
  actions="$(sed -n 's/^[[:space:]]*action[[:space:]]\{1,\}\([A-Za-z_][A-Za-z0-9_]*\).*/\1/p' "$ROOT/$FILE" | grep -vxE 'init|step' || true)"
  for a in $actions; do
    printf '%s\n' "$names" | grep -qx "event $a" || miss_s="$miss_s $a"
  done
  echo "PARITY missing-in-model:${miss_m:- none}"
  echo "PARITY missing-in-sheet:${miss_s:- none}"
  echo "PARITY note: names only; guards and effects are not compared (advisory, never blocks)"
}

# Drop any line that carries a code-proof token, so tool output can never forge one.
sanitize() { grep -viE 'negative control|exit:|verdict:|command:|result:' || true; }

table_digest() {
  local f sec
  if [ -f "$ROOT/kit.toml" ] && grep -qE "^\[dev\.prove\.$ID\]" "$ROOT/kit.toml"; then f="$ROOT/kit.toml"; sec="dev.prove.$ID"
  else f="$ROOT/.kit.toml"; sec="prove.$ID"; fi
  [ -f "$f" ] || { echo "none"; return 0; }
  awk -v s="[$sec]" '/^\[/ { on = ($0 == s); next } on' "$f" | git hash-object --stdin
}

cmd_record() {
  load_cfg "${1:-}"; need_tool; shift
  local ledger=0 out="" ts
  while [ "$#" -gt 0 ]; do
    case "$1" in --ledger) ledger=1 ;; --out) out="${2:-}"; shift ;; *) usage ;; esac
    shift
  done
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  [ -n "$out" ] || out="$ROOT/docs/verification/$ID/runs/$ts-model.md"
  mkdir -p "$(dirname "$out")"
  local self="$PROVE_SELF/run.sh" x o rc reds=0 nred=0 wits=0 nwit=0 green=0 body="" verdict=PASS
  local -a list wlist
  IFS=',' read -r -a list <<< "$INVS"
  for x in "${list[@]}"; do
    nred=$((nred + 1)); rc=0; o="$(bash "$self" negctl "$ID" "$x" 2>&1)" || rc=$?
    [ "$rc" -eq 0 ] && reds=$((reds + 1))
    body="$body
### MODEL CONTROL (invariant break, $x)
Model-command: bash lib/prove/run.sh negctl $ID $x
Model-output:
$(printf '%s\n' "$o" | sanitize | sed 's/^/  /')
Model-result: $([ "$rc" -eq 0 ] && echo 'RED as expected' || echo 'NOT RED (control failed)')
"
  done
  if [ -n "$WITS" ]; then IFS=',' read -r -a wlist <<< "$WITS"; else wlist=(); fi
  for x in "${wlist[@]+"${wlist[@]}"}"; do
    nwit=$((nwit + 1)); rc=0; o="$(bash "$self" witness "$ID" "$x" 2>&1)" || rc=$?
    [ "$rc" -eq 0 ] && wits=$((wits + 1))
    body="$body
### MODEL CONTROL (witness, $x)
Model-command: bash lib/prove/run.sh witness $ID $x
Model-output:
$(printf '%s\n' "$o" | sanitize | sed 's/^/  /')
Model-result: $([ "$rc" -eq 0 ] && echo 'RED as expected' || echo 'NOT REACHED (control failed)')
"
  done
  rc=0; o="$(bash "$self" check "$ID" 2>&1)" || rc=$?
  [ "$rc" -eq 0 ] && green=1
  { [ "$green" -eq 1 ] && [ "$reds" -eq "$nred" ] && [ "$wits" -eq "$nwit" ]; } || verdict=FAIL
  local head blob binds="" b
  head="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo none)"
  blob="$(git -C "$ROOT" hash-object "$ROOT/$FILE")"
  for b in $(cfg binds | tr ',' ' '); do
    if [ -f "$ROOT/$b" ]; then binds="$binds $b blob=$(git -C "$ROOT" hash-object "$ROOT/$b")"; else binds="$binds $b blob=missing"; fi
  done
  {
    echo "## Model proof: $ID ($TOOL, mode=$MODE, max_steps=$STEPS)"
    echo "Model: $FILE blob=$blob"
    echo "Binds:${binds:- none}"
    echo "Table-digest: $(table_digest)"
    echo "Proven-at: $head"
    echo "Invariants: $INVS"
    echo "Witnesses: ${WITS:-none}"
    if [ "$MODE" = simulate ]; then echo "Scope: model only, random simulation (sampled, not a proof); the bash is not replayed by this runner"
    else echo "Scope: model only, bounded check to max_steps; the bash is not replayed by this runner"; fi
    printf '%s\n' "$body"
    echo "### Model check"
    echo "Model-command: bash lib/prove/run.sh check $ID"
    echo "Model-output:"
    printf '%s\n' "$o" | sanitize | sed 's/^/  /'
    echo "Model-verdict: $verdict"
  } > "$out"
  echo "PROVE-RECORD file=${out#"$ROOT"/} verdict=$verdict red=$reds/$nred witness=$wits/$nwit"
  local rid safe root
  if rid="$(bash "$LIB_ROOT/gate/gate-ledger.sh" rid 2>/dev/null)" && [ -n "$rid" ]; then
    safe="$(printf '%s' "$rid" | tr '/ ' '--' | tr -cd '[:alnum:]._-')"
    root="$(bash "$LIB_ROOT/ledger/ledger.sh" root 2>/dev/null || true)"
    if [ "$ledger" -eq 1 ] || { [ -n "$root" ] && [ -f "$root/runs/$safe.log" ]; }; then
      bash "$LIB_ROOT/ledger/ledger.sh" append "runs/$safe.log" \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ) | PROVE | $ID | tool=$TOOL mode=$MODE steps=$STEPS inv=$([ "$green" -eq 1 ] && echo "${#list[@]}" || echo 0)/${#list[@]} red=$reds/$nred witness=$wits/$nwit model_blob=$(printf '%s' "$blob" | cut -c1-12) | sha=$head"
      echo "PROVE-LEDGER rid=$safe"
    fi
  fi
  [ "$verdict" = PASS ]
}

main() {
  local verb="${1:-}"; shift 2>/dev/null || true
  case "$verb" in
    detect)  cmd_detect "$@" ;;
    check)   cmd_check "$@" ;;
    negctl)  cmd_negctl "$@" ;;
    witness) cmd_witness "$@" ;;
    parity)  cmd_parity "$@" ;;
    record)  cmd_record "$@" ;;
    *) usage ;;
  esac
}

main "$@"
