#!/usr/bin/env bash
# tla.sh -- run a repo's TLA+ state-machine checks with everystate (kit-verify, kit-design).
#
# For a repo that keeps formal models of a high-risk state machine (concurrent or distributed
# coordination, resource packing, money or ledger invariants, a critical lifecycle) under
# specs/tla/. A repo with no specs/tla/ gets one SKIP line and exit 0, so a repo that never
# adopted this sees no change.
#
# Layout it reads (spec-dir default specs/tla, override with --spec-dir):
#   <Spec>.tla                        the model
#   <Spec>.cfg, <Spec>_<Focus>.cfg    clean configurations: each must pass (exit 0)
#   bugs/<Spec>_Bug<Name>.cfg         negative controls: each must be REFUTED, by the property the
#                                     config names (its last INVARIANT or PROPERTY line)
#   <Spec>_Finding.cfg                a recorded finding: refuted on purpose, run as a control
# A config picks its spec by name: the exact `<name>.tla`, else the name before `_Bug` or `_Finding`,
# else the name before the first `_`.
#
# Steps, in order:
#   1. every clean config passes; their wall clock is compared to the budget (default 10 s)
#   2. every control is refuted: the exit code (12 safety, 13 action property or liveness) and the
#      violated property name are asserted, so a parse error (150, 151) never counts as a refutation
#   3. the repo's conform command, when one is set: the real code emits traces and
#      `everystate conform` checks them against the model
#
# Config (kit.toml [dev.verify.tla] or [verify.tla], or .kit.toml [verify.tla]); a flag wins:
#   conform_cmd        one simple command (no ; & | < > backtick $( ), split on spaces, run directly with
#                      no shell, from the repo root. Non-zero is a failure. Trust: it runs code from
#                      THIS checkout, with the same trust as the test suite /kit:verify already runs.
#                      It runs from a repo config file only when that file is tracked and unmodified, so
#                      what runs is what the PR shows; otherwise it is a FAIL (pass --conform-cmd to
#                      run an uncommitted one on purpose).
#   budget_seconds     wall-clock budget for step 1 (default 10)
#   require            true: a missing everystate fails (exit 2) instead of skipping (default false)
#   everystate_version the version the models were validated on (default 0.4.1); another one warns
#
# Usage:
#   tla.sh check [--repo DIR] [--spec-dir REL] [--require] [--budget SECS]
#                [--conform-cmd CMD | --no-conform] [--strict]
#     --require   a missing everystate is exit 2, never a skip
#     --strict    count WARN as blocking too
#
# Output: TSV `<status>\t<item>\t<detail>` with status PASS, RED (a control, refuted as wanted), SKIP,
#   WARN or FAIL, then `SUMMARY\t...`. Exit: 0 clean, skipped or warn only; 1 a check failed (any WARN
#   under --strict); 2 the check could not run (no everystate under --require, a bad config) or bad usage.

set -euo pipefail
export LC_ALL=C

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

REPO="."; SPEC_REL="specs/tla"; REQUIRE=""; BUDGET=""; CONFORM=""; NO_CONFORM=0; STRICT=0
MIN_CONTROLS=2
EXPECT_VERSION_DEFAULT="0.4.1"

usage() { sed -n '2,/^# Output/p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "tla: $*" >&2; exit 2; }

CMD="${1:-}"
case "$CMD" in
  check) shift ;;
  -h|--help|help|"") usage; if [ -z "$CMD" ]; then exit 2; fi; exit 0 ;;
  *) die "unknown verb '$CMD' (try: check)" ;;
esac
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ $# -ge 2 ] || die "--repo needs a directory"; REPO="$2"; shift 2 ;;
    --spec-dir) [ $# -ge 2 ] || die "--spec-dir needs a path"; SPEC_REL="$2"; shift 2 ;;
    --require) REQUIRE="true"; shift ;;
    --budget) [ $# -ge 2 ] || die "--budget needs a number of seconds"; BUDGET="$2"; shift 2 ;;
    --conform-cmd) [ $# -ge 2 ] || die "--conform-cmd needs a command"; CONFORM="$2"; shift 2 ;;
    --no-conform) NO_CONFORM=1; shift ;;
    --strict) STRICT=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown flag '$1'" ;;
  esac
done

[ -d "$REPO" ] || die "not a directory: $REPO"
ROOT="$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null || true)"
[ -n "$ROOT" ] || ROOT="$REPO"
ROOT="$(cd "$ROOT" && pwd -P)"
case "$SPEC_REL" in /*|..|../*|*/..|*/../*) die "--spec-dir must be a path inside the repo: $SPEC_REL" ;; esac
SPEC_DIR="$ROOT/$SPEC_REL"

if [ ! -d "$SPEC_DIR" ]; then
  printf 'SKIP\t%s\tno %s in this repo\n' "$(basename "$ROOT")" "$SPEC_REL"
  exit 0
fi

# --- config: flags win over [verify.tla] ---
export KIT_PROJECT_ROOT="$ROOT"
# shellcheck source=lib/config/kit-config.sh
. "$SELF_DIR/../config/kit-config.sh"

# cfg KEY DEFAULT: sets CFG_VAL and CFG_SRC. Order: kit.toml [dev.verify.tla], .kit.toml [verify.tla],
# kit.toml [verify.tla], then the operator and kit-root files (CFG_SRC empty: not carried by a PR).
cfg() {
  CFG_SRC="$ROOT/kit.toml"; CFG_VAL="$(_kit_toml_get "$CFG_SRC" dev.verify.tla "$1")"
  if [ -z "$CFG_VAL" ]; then CFG_SRC="$ROOT/.kit.toml"; CFG_VAL="$(_kit_toml_get "$CFG_SRC" verify.tla "$1")"; fi
  if [ -z "$CFG_VAL" ]; then CFG_SRC="$ROOT/kit.toml"; CFG_VAL="$(_kit_toml_get "$CFG_SRC" verify.tla "$1")"; fi
  if [ -z "$CFG_VAL" ]; then CFG_SRC=""; CFG_VAL="$(_kit_toml_get "$(kit_config_operator)" verify.tla "$1")"; fi
  if [ -z "$CFG_VAL" ]; then CFG_VAL="$(_kit_toml_get "$(kit_config_root)" verify.tla "$1")"; fi
  if [ -z "$CFG_VAL" ]; then CFG_VAL="$2"; fi
}
if [ -z "$REQUIRE" ]; then cfg require false; REQUIRE="$CFG_VAL"; fi
if [ -z "$BUDGET" ]; then cfg budget_seconds 10; BUDGET="$CFG_VAL"; fi
cfg everystate_version "$EXPECT_VERSION_DEFAULT"; EXPECT_VERSION="$CFG_VAL"
CONFORM_SRC=""
if [ "$NO_CONFORM" -eq 0 ] && [ -z "$CONFORM" ]; then cfg conform_cmd ""; CONFORM="$CFG_VAL"; CONFORM_SRC="$CFG_SRC"; fi
case "$BUDGET" in ''|*[!0-9.]*) die "budget must be a number of seconds: $BUDGET" ;; esac
case "$REQUIRE" in true|false) ;; *) die "require must be true or false: $REQUIRE" ;; esac
# shellcheck disable=SC2016  # the '$(' is a literal pattern, not an expansion
case "$CONFORM" in
  *[\;\&\|\<\>\`]*|*'$('*) die "conform_cmd must be one simple command (no ; & | < > backtick or \$( ): $CONFORM" ;;
esac

if ! command -v everystate >/dev/null 2>&1; then
  cat >&2 <<EOF
tla: everystate is not on PATH. Install the validated version ($EXPECT_VERSION) with one of:
  npm install -g everystate@$EXPECT_VERSION
  cargo install everystate --version $EXPECT_VERSION
EOF
  if [ "$REQUIRE" = "true" ]; then
    printf 'FAIL\t%s\teverystate missing and --require is set\n' "$SPEC_REL"
    exit 2
  fi
  printf 'SKIP\t%s\teverystate not installed (install it, or pass --require to fail instead)\n' "$SPEC_REL"
  exit 0
fi

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || die "no temp dir"
trap 'rm -rf "$TMPROOT"' EXIT
OUTF="$TMPROOT/out"; ERRF="$TMPROOT/err"

BLOCK=0; WARNS=0; NCLEAN=0; NCTL=0; GEN=0; DIST=0
fail() { printf 'FAIL\t%s\t%s\n' "$1" "$2"; BLOCK=$((BLOCK + 1)); }
warn() { printf 'WARN\t%s\t%s\n' "$1" "$2"; WARNS=$((WARNS + 1)); }

now() { perl -MTime::HiRes=time -e 'printf "%.3f", time' 2>/dev/null || date +%s; }
secs_since() { awk -v a="$1" -v b="$(now)" 'BEGIN { printf "%.2f", b - a }'; }

have="$(everystate -help 2>&1 || true)"; have="${have%%$'\n'*}"
case "$have" in
  *"everystate $EXPECT_VERSION "*) ;;
  *) warn "everystate" "on PATH is '${have:-unknown}', models were validated on $EXPECT_VERSION" ;;
esac

# json_field KEY: a string or number field of the last JSON line of $OUTF.
json_field() {
  tail -n 1 "$OUTF" | grep -o "\"$1\":\(\"[^\"]*\"\|[0-9]*\)" | head -n 1 | sed "s/^\"$1\"://; s/\"//g" || true
}

# spec_for BASE: the .tla a config belongs to, or empty.
spec_for() {
  local b="$1" c
  for c in "$b" "${b%%_Bug*}" "${b%%_Finding*}" "${b%%_*}"; do
    if [ -f "$SPEC_DIR/$c.tla" ]; then printf '%s.tla' "$c"; return 0; fi
  done
}

# run_es CFG SPEC [workers]: run everystate inside the spec dir; sets CODE.
run_es() {
  CODE=0
  if [ -n "${3:-}" ]; then
    (cd "$SPEC_DIR" && everystate -json -workers "$3" -config "$1" "$2") >"$OUTF" 2>"$ERRF" || CODE=$?
  else
    (cd "$SPEC_DIR" && everystate -json -config "$1" "$2") >"$OUTF" 2>"$ERRF" || CODE=$?
  fi
}

echo "# everystate: ${have:-unknown} (validated on $EXPECT_VERSION); spec dir $SPEC_REL"

# --- 1. clean configs ---
T0="$(now)"
for f in "$SPEC_DIR"/*.cfg; do
  [ -f "$f" ] || continue
  base="$(basename "$f" .cfg)"
  case "$base" in *_Finding) continue ;; esac
  spec="$(spec_for "$base")"
  if [ -z "$spec" ]; then fail "$base.cfg" "no matching .tla in $SPEC_REL"; continue; fi
  NCLEAN=$((NCLEAN + 1))
  t="$(now)"
  run_es "$base.cfg" "$spec" 4
  if [ "$CODE" -eq 0 ]; then
    g="$(json_field generated)"; d="$(json_field distinct)"
    GEN=$((GEN + ${g:-0})); DIST=$((DIST + ${d:-0}))
    printf 'PASS\t%s\tstates=%s distinct=%s %ss\n' "$base.cfg" "${g:-?}" "${d:-?}" "$(secs_since "$t")"
  else
    fail "$base.cfg" "exit $CODE (want 0): $(json_field status) $(json_field name)"
  fi
done
CLEAN_SECS="$(secs_since "$T0")"
if [ "$NCLEAN" -eq 0 ]; then fail "$SPEC_REL" "no clean .cfg found: a model with no configuration proves nothing"; fi
if awk -v t="$CLEAN_SECS" -v b="$BUDGET" 'BEGIN { exit !(t > b) }'; then
  warn "budget" "clean configs took ${CLEAN_SECS}s, over the ${BUDGET}s budget"
fi

# --- 2. negative controls ---
# expect_red CFG(rel to spec dir) SPEC
expect_red() {
  local cfg="$1" spec="$2" line kind name want status got
  line="$(grep -E '^(INVARIANT|PROPERTY)[[:space:]]' "$SPEC_DIR/$cfg" | tail -n 1 || true)"
  kind="$(printf '%s' "$line" | awk '{print $1}')"; name="$(printf '%s' "$line" | awk '{print $2}')"
  if [ -z "$name" ]; then fail "$cfg" "a control must name the INVARIANT or PROPERTY it refutes"; return; fi
  run_es "$cfg" "$spec"
  status="$(json_field status)"; got="$(json_field name)"
  want=-1
  case "$kind:$status" in
    INVARIANT:invariant|INVARIANT:invariant-init) want=12 ;;
    PROPERTY:action-property|PROPERTY:liveness) want=13 ;;
  esac
  if [ "$CODE" -ne "$want" ] || { [ "$status" != "liveness" ] && [ "$got" != "$name" ]; }; then
    fail "$cfg" "exit $CODE status '${status:-none}' name '${got:-none}', want a refutation of $name (exit 12 or 13): the control is vacuous or broken"
    return
  fi
  printf 'RED\t%s\trefuted %s (%s, exit %s, counterexample of %s steps)\n' \
    "$cfg" "$name" "$status" "$CODE" "$(grep -o '"action":' "$OUTF" | wc -l | tr -d ' ')"
}

for f in "$SPEC_DIR"/bugs/*.cfg "$SPEC_DIR"/*_Finding.cfg; do
  [ -f "$f" ] || continue
  base="$(basename "$f" .cfg)"
  rel="${f#"$SPEC_DIR"/}"
  spec="$(spec_for "$base")"
  NCTL=$((NCTL + 1))
  if [ -z "$spec" ]; then fail "$rel" "no matching .tla in $SPEC_REL"; continue; fi
  expect_red "$rel" "$spec"
done
if [ "$NCTL" -lt "$MIN_CONTROLS" ]; then
  warn "controls" "$NCTL negative controls under $SPEC_REL/bugs, want at least $MIN_CONTROLS: a model nobody tried to break is unproven"
fi

# --- 3. conform ---
if [ "$NO_CONFORM" -eq 1 ]; then
  printf 'SKIP\tconform\t--no-conform\n'
elif [ -z "$CONFORM" ]; then
  printf 'SKIP\tconform\tno conform_cmd ([verify.tla] or --conform-cmd): the model is not tied to the real code\n'
elif [ -n "$CONFORM_SRC" ] && ! kit_config_tracked_clean "$CONFORM_SRC"; then
  fail "conform" "conform_cmd comes from $(basename "$CONFORM_SRC"), which is not committed or has local edits: commit it, or pass --conform-cmd to run it on purpose"
else
  read -r -a words <<<"$CONFORM"
  tc="$(now)"; CODE=0
  (cd "$ROOT" && "${words[@]}") >"$OUTF" 2>&1 || CODE=$?
  if [ "$CODE" -eq 0 ]; then
    printf 'PASS\tconform\t%s (%ss)\n' "$CONFORM" "$(secs_since "$tc")"
  else
    tail -n 15 "$OUTF" | sed 's/^/    /'
    fail "conform" "'$CONFORM' exited $CODE"
  fi
fi

printf 'SUMMARY\t%s clean\t%s controls\t%s blocking\t%s warnings\t%ss\tstates=%s distinct=%s\n' \
  "$NCLEAN" "$NCTL" "$BLOCK" "$WARNS" "$CLEAN_SECS" "$GEN" "$DIST"
if [ "$BLOCK" -gt 0 ] || { [ "$STRICT" -eq 1 ] && [ "$WARNS" -gt 0 ]; }; then exit 1; fi
exit 0
