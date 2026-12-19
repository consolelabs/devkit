#!/usr/bin/env bash
# agent-gate.sh <agent-path> -- deterministic structural gate for a read-only review agent:
# read-only tools, valid model tier, name off the retired review suffixes. Exit 0 = all pass.
set -uo pipefail
PASS=0; FAIL=0; TOTAL=0
RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'
assert() { TOTAL=$((TOTAL+1)); if [ "$2" -eq 0 ]; then echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS+1)); else echo -e "  ${RED}FAIL${NC} $1"; FAIL=$((FAIL+1)); fi; }

# Frontmatter tool lines that would let a reviewer write: Edit/Write or a bare Bash.
tools_violation() {
  awk '/^---$/{c++; next} c==1' "$1" \
    | grep -E '^[[:space:]]*-[[:space:]]*(Edit|Write|NotebookEdit|MultiEdit)[[:space:]]*$|^[[:space:]]*-[[:space:]]*Bash[[:space:]]*$'
}

A="${1:-}"
[ -f "$A" ] || { echo "usage: agent-gate.sh <agent-path>" >&2; exit 64; }
N=$(basename "$A" .md)
echo "=== agent gate: $A ==="
VIOL="$(tools_violation "$A")"
rc=0; [ -z "$VIOL" ] || rc=1; assert "gate: $N declares read-only tools only" "$rc"
MODEL=$(awk -F': *' '/^---$/{c++; if(c==2)exit} c==1 && /^model:/{print $2; exit}' "$A" | tr -d '[:space:]')
{ trap '' PIPE; echo "$MODEL" 2>/dev/null || :; } | grep -qE '^(sonnet|haiku|opus)$'; assert "gate: $N model tier valid ($MODEL)" $?
if { trap '' PIPE; echo "$N" 2>/dev/null || :; } | grep -qE -- '-checker$|-auditor$|^reviewer$|-validate$'; then
  assert "gate: $N name is not a retired review suffix" 1
else
  assert "gate: $N name is not a retired review suffix" 0
fi
echo ""; echo "=== $PASS/$TOTAL passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
