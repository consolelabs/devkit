#!/usr/bin/env bash
# test-spec-critique-contract.sh -- contract test (with negative controls) for the
# Pre-Code Cross-Family Spec/ADR Critique rule across docs/WORKFLOW.md, commands/spec.md,
# commands/design.md, and AGENTS.md, plus a live gate-ledger.sh recording check.
#
# Run: bash tests/test-spec-critique-contract.sh
set -uo pipefail
export LC_ALL=C

KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-no-operator.$$"
unset XDG_STATE_HOME XDG_CACHE_HOME XDG_CONFIG_HOME

PASS=0; FAIL=0; TOTAL=0
RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'
ok() { TOTAL=$((TOTAL + 1)); PASS=$((PASS + 1)); echo -e "  ${GREEN}PASS${NC} $1"; }
no() { TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC} $1 ${2:-}" >&2; }

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/kit-spec-critique.XXXXXX")" || exit 1
trap 'rm -rf "$TMPD"' EXIT

# Extract a named markdown section from a file (heading through next heading of same/higher level).
section_of() { # <file> <heading-regex>
  awk -v re="$2" '
    $0 ~ re { on = 1; print; next }
    on && /^#{1,3} / { exit }
    on { print }
  ' "$1"
}

check_contract() { # <root> -> prints errors on stdout, returns 0 if clean else 1
  local root="$1" bad=0
  local wf="$root/docs/WORKFLOW.md"
  local sp="$root/commands/spec.md"
  local ds="$root/commands/design.md"
  local ag="$root/AGENTS.md"

  local wf_sec sp_sec ds_sec
  wf_sec="$(section_of "$wf" '^### Pre-code cross-family spec/ADR critique$')"
  sp_sec="$(section_of "$sp" '^### Step 5b: Pre-code cross-family adversarial critique$')"
  ds_sec="$(section_of "$ds" '^### Step 5e: Pre-code cross-family adversarial critique$')"

  if [ -z "$wf_sec" ]; then echo "docs/WORKFLOW.md: missing Pre-code cross-family spec/ADR critique section"; bad=1; fi
  if [ -z "$sp_sec" ]; then echo "commands/spec.md: missing Step 5b Pre-code cross-family adversarial critique section"; bad=1; fi
  if [ -z "$ds_sec" ]; then echo "commands/design.md: missing Step 5e Pre-code cross-family adversarial critique section"; bad=1; fi

  # Check docs/WORKFLOW.md contract
  case "$wf_sec" in *'full'*'critique paths'*'hooks/'*'lib/gate/'*) ;; *) echo "docs/WORKFLOW.md: missing full/critique-paths trigger"; bad=1 ;; esac
  case "$wf_sec" in *'distinct from the ship-gate hard-path set'*) ;; *) echo "docs/WORKFLOW.md: missing distinction from ship-gate hard-path set"; bad=1 ;; esac
  case "$wf_sec" in *'different-model-family'*) ;; *) echo "docs/WORKFLOW.md: missing different-model-family requirement"; bad=1 ;; esac
  case "$wf_sec" in *'fresh-context'*) ;; *) echo "docs/WORKFLOW.md: missing fresh-context requirement"; bad=1 ;; esac
  case "$wf_sec" in *'interface contracts'*'failure modes'*'security'*'negative controls'*) ;; *) echo "docs/WORKFLOW.md: missing required critique lenses"; bad=1 ;; esac
  case "$wf_sec" in *'never satisfies this rule'*'record <rid> spec-critique ran'*) ;; *) echo "docs/WORKFLOW.md: missing standalone spec-critique ledger record rule"; bad=1 ;; esac
  case "$wf_sec" in *'tiny'*'small'*'normal'*'bug'*'backfill'*'exempt'*) ;; *) echo "docs/WORKFLOW.md: missing tiny/small/normal/bug/backfill exemption"; bad=1 ;; esac
  case "$wf_sec" in *'commands/spec.md'*'commands/design.md'*) ;; *) echo "docs/WORKFLOW.md: missing cross-refs to commands/spec.md and commands/design.md"; bad=1 ;; esac

  # Check commands/spec.md contract
  case "$sp_sec" in *'full'*'critique paths'*) ;; *) echo "commands/spec.md: missing full/critique-paths trigger"; bad=1 ;; esac
  case "$sp_sec" in *'after `Validate` APPROVED and before build'*'fold-diff check'*) ;; *) echo "commands/spec.md: missing post-Validate/pre-build ordering"; bad=1 ;; esac
  case "$sp_sec" in *'different-model-family'*) ;; *) echo "commands/spec.md: missing different-model-family requirement"; bad=1 ;; esac
  case "$sp_sec" in *'never satisfies this rule'*'outcome <rid> spec-critique start'*'record <rid> spec-critique ran'*'outcome <rid> spec-critique end'*) ;; *) echo "commands/spec.md: missing standalone bracketed spec-critique ledger record"; bad=1 ;; esac
  case "$sp_sec" in *'tiny'*'small'*'normal'*'bug'*'backfill'*'exempt'*) ;; *) echo "commands/spec.md: missing tiny/small/normal/bug/backfill exemption"; bad=1 ;; esac
  case "$sp_sec" in *'../docs/WORKFLOW.md#pre-code-cross-family-specadr-critique'*'commands/design.md'*) ;; *) echo "commands/spec.md: missing cross-refs to docs/WORKFLOW.md and commands/design.md"; bad=1 ;; esac

  # Check commands/design.md contract
  case "$ds_sec" in *'full'*'critique paths'*) ;; *) echo "commands/design.md: missing full/critique-paths trigger"; bad=1 ;; esac
  case "$ds_sec" in *'different-model-family'*) ;; *) echo "commands/design.md: missing different-model-family requirement"; bad=1 ;; esac
  case "$ds_sec" in *'outcome <rid> spec-critique start'*'record <rid> spec-critique ran'*'outcome <rid> spec-critique end'*) ;; *) echo "commands/design.md: missing bracketed spec-critique ledger record"; bad=1 ;; esac
  case "$ds_sec" in *'tiny'*'small'*'normal'*'bug'*'backfill'*'exempt'*) ;; *) echo "commands/design.md: missing tiny/small/normal/bug/backfill exemption"; bad=1 ;; esac
  case "$ds_sec" in *'../docs/WORKFLOW.md#pre-code-cross-family-specadr-critique'*'commands/spec.md'*) ;; *) echo "commands/design.md: missing cross-refs to docs/WORKFLOW.md and commands/spec.md"; bad=1 ;; esac

  # Check AGENTS.md minimal pointer
  local ag_line
  ag_line="$(grep -F 'Pre-code spec/ADR critique' "$ag" 2>/dev/null || true)"
  if [ -z "$ag_line" ]; then
    echo "AGENTS.md: missing Pre-code spec/ADR critique pointer"; bad=1
  else
    case "$ag_line" in
      *'critique-path'*'different-model-family'*'spec-critique'*'docs/WORKFLOW.md'*'tiny'*'small'*'normal'*'bug'*'backfill'*'exempt'*) ;;
      *) echo "AGENTS.md: incomplete Pre-code spec/ADR critique pointer"; bad=1 ;;
    esac
  fi

  return "$bad"
}

make_fixture() { # <dir>
  local d="$1"
  mkdir -p "$d/docs" "$d/commands"
  cp "$KIT_DIR/docs/WORKFLOW.md" "$d/docs/WORKFLOW.md"
  cp "$KIT_DIR/commands/spec.md" "$d/commands/spec.md"
  cp "$KIT_DIR/commands/design.md" "$d/commands/design.md"
  cp "$KIT_DIR/AGENTS.md" "$d/AGENTS.md"
}

echo "=== 1. Live repo contract check ==="
out="$(check_contract "$KIT_DIR")"
rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then
  ok "live repo satisfies pre-code cross-family spec/ADR critique contract"
else
  no "live repo failed contract check" "($out)"
fi

echo "=== 2. Dynamic gate-ledger.sh spec-critique recording check ==="
LEDGER_HOME="$TMPD/home"
LEDGER_STATE="$TMPD/state"
LEDGER_CACHE="$TMPD/cache"
LEDGER_CFG="$TMPD/config"
mkdir -p "$LEDGER_HOME" "$LEDGER_STATE" "$LEDGER_CACHE" "$LEDGER_CFG"
GL="$KIT_DIR/lib/gate/gate-ledger.sh"
RID="critique-contract-test"
gl_iso() {
  HOME="$LEDGER_HOME" XDG_STATE_HOME="$LEDGER_STATE" XDG_CACHE_HOME="$LEDGER_CACHE" XDG_CONFIG_HOME="$LEDGER_CFG" \
    bash "$GL" "$@"
}
if gl_iso start "$RID" full full spec-feature spec-feature devkit >/dev/null 2>&1 \
  && gl_iso outcome "$RID" spec-critique start >/dev/null 2>&1 \
  && gl_iso record "$RID" spec-critique ran "REVISE family=gemini findings=4" >/dev/null 2>&1 \
  && gl_iso outcome "$RID" spec-critique end caught=true >/dev/null 2>&1; then
  shown="$(gl_iso show "$RID" 2>&1)"
  case "$shown" in
    *'| OUTCOME | spec-critique | start |'*'| GATE | spec-critique | ran | REVISE family=gemini findings=4'*'| OUTCOME | spec-critique | end |'*)
      ok "gate-ledger.sh records bracketed spec-critique cleanly" ;;
    *)
      no "gate-ledger.sh show output missing expected spec-critique lines" "($shown)" ;;
  esac
else
  no "gate-ledger.sh failed to record spec-critique"
fi

echo "=== 3. Negative controls (mutations must turn RED) ==="

# NC1: strip different-model-family from docs/WORKFLOW.md
FX1="$TMPD/nc1"; make_fixture "$FX1"
sed 's/different-model-family/same-model-family/g' "$FX1/docs/WORKFLOW.md" > "$FX1/docs/WORKFLOW.md.tmp"
mv "$FX1/docs/WORKFLOW.md.tmp" "$FX1/docs/WORKFLOW.md"
out="$(check_contract "$FX1")"; rc=$?
if [ "$rc" -ne 0 ] && case "$out" in *"docs/WORKFLOW.md: missing different-model-family requirement"*) true ;; *) false ;; esac; then
  ok "negative control 1: dropping different-model-family in docs/WORKFLOW.md fails"
else
  no "negative control 1: expected failure on missing different-model-family" "(rc=$rc out=$out)"
fi

# NC2: strip tiny/small/normal/bug/backfill exemption from commands/spec.md
FX2="$TMPD/nc2"; make_fixture "$FX2"
sed 's/`tiny`, `small`, `normal`, `bug`, and `backfill` lanes are exempt/all lanes run this/g' "$FX2/commands/spec.md" > "$FX2/commands/spec.md.tmp"
mv "$FX2/commands/spec.md.tmp" "$FX2/commands/spec.md"
out="$(check_contract "$FX2")"; rc=$?
if [ "$rc" -ne 0 ] && case "$out" in *"commands/spec.md: missing tiny/small/normal/bug/backfill exemption"*) true ;; *) false ;; esac; then
  ok "negative control 2: dropping tiny/small/normal/bug/backfill exemption in commands/spec.md fails"
else
  no "negative control 2: expected failure on missing tiny/small/normal/bug/backfill exemption" "(rc=$rc out=$out)"
fi

# NC3: strip spec-critique ledger record from commands/design.md
FX3="$TMPD/nc3"; make_fixture "$FX3"
grep -v 'record <rid> spec-critique ran' "$FX3/commands/design.md" > "$FX3/commands/design.md.tmp"
mv "$FX3/commands/design.md.tmp" "$FX3/commands/design.md"
out="$(check_contract "$FX3")"; rc=$?
if [ "$rc" -ne 0 ] && case "$out" in *"commands/design.md: missing bracketed spec-critique ledger record"*) true ;; *) false ;; esac; then
  ok "negative control 3: dropping spec-critique ledger record in commands/design.md fails"
else
  no "negative control 3: expected failure on missing spec-critique ledger record" "(rc=$rc out=$out)"
fi

# NC4: strip Pre-code spec/ADR critique pointer from AGENTS.md
FX4="$TMPD/nc4"; make_fixture "$FX4"
grep -v 'Pre-code spec/ADR critique' "$FX4/AGENTS.md" > "$FX4/AGENTS.md.tmp"
mv "$FX4/AGENTS.md.tmp" "$FX4/AGENTS.md"
out="$(check_contract "$FX4")"; rc=$?
if [ "$rc" -ne 0 ] && case "$out" in *"AGENTS.md: missing Pre-code spec/ADR critique pointer"*) true ;; *) false ;; esac; then
  ok "negative control 4: dropping Pre-code spec/ADR critique pointer in AGENTS.md fails"
else
  no "negative control 4: expected failure on missing AGENTS.md pointer" "(rc=$rc out=$out)"
fi

# NC5: re-introducing term collision ("hard paths" instead of "critique paths") in docs/WORKFLOW.md fails
FX5="$TMPD/nc5"; make_fixture "$FX5"
sed 's/critique paths/hard paths/g' "$FX5/docs/WORKFLOW.md" > "$FX5/docs/WORKFLOW.md.tmp"
mv "$FX5/docs/WORKFLOW.md.tmp" "$FX5/docs/WORKFLOW.md"
out="$(check_contract "$FX5")"; rc=$?
if [ "$rc" -ne 0 ] && case "$out" in *"docs/WORKFLOW.md: missing full/critique-paths trigger"*) true ;; *) false ;; esac; then
  ok "negative control 5: colliding term hard paths in docs/WORKFLOW.md fails"
else
  no "negative control 5: expected failure on critique paths term collision" "(rc=$rc out=$out)"
fi

echo ""
echo "=== Results: $PASS/$TOTAL passed ==="
[ "$FAIL" -eq 0 ]
