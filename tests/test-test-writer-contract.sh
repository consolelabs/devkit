#!/usr/bin/env bash
# test-test-writer-contract.sh -- SPEC-203 TASK-007.
#
# Pins two contracts that make agents/test-writer.md + commands/test-write.md safe to
# dispatch autonomously:
#   AC1  agents/test-writer.md's `tools:` frontmatter grants no BARE Bash (only the scoped
#        test-runner Bash(...) patterns), matching agents/task-verifier.md's allowlist shape.
#   AC2  commands/test-write.md documents an explicit STOP branch when the resolved spec has no
#        `## Test plan` -- it never unconditionally proceeds to dispatch kit:test-writer.
#   AC3  NEGATIVE CONTROL: a fixture spec with no `## Test plan` is run through a reimplementation
#        of that documented check, proving the fixture DOES trip the stop condition; a fixture with
#        a plan runs through the same check to confirm it discriminates.
#
# Run: bash tests/test-test-writer-contract.sh   (exit 0 = all AC green)

set -uo pipefail
KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
AGENT="$KIT_DIR/agents/test-writer.md"
CMD="$KIT_DIR/commands/test-write.md"

PASS=0; FAIL=0; TOTAL=0
RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'
assert() { TOTAL=$((TOTAL+1)); if [ "$2" -eq 0 ]; then echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS+1)); else echo -e "  ${RED}FAIL${NC} $1 ${3:-}"; FAIL=$((FAIL+1)); fi; }

echo "=== AC1: agents/test-writer.md grants no bare Bash, only scoped test-runner patterns ==="

assert "agents/test-writer.md exists" "$([ -f "$AGENT" ] && echo 0 || echo 1)"

# frontmatter = the block between the first and second '---' line
FRONTMATTER="$(awk '/^---$/{c++; next} c==1' "$AGENT")"

if { trap '' PIPE; printf '%s\n' "$FRONTMATTER" 2>/dev/null || :; } | grep -qE '^[[:space:]]*-[[:space:]]*Bash[[:space:]]*$'; then
  RC=1
else
  RC=0
fi
assert "no bare '- Bash' tools entry (list form)" $RC

if { trap '' PIPE; printf '%s\n' "$FRONTMATTER" 2>/dev/null || :; } | grep -qE ',[[:space:]]*Bash[[:space:]]*[,)]|\(Bash[[:space:]]*[,)]'; then
  RC=1
else
  RC=0
fi
assert "no bare ' Bash,' / ' Bash)' token in an inline tools list either" $RC

{ trap '' PIPE; printf '%s\n' "$FRONTMATTER" 2>/dev/null || :; } | grep -qE '^[[:space:]]*-[[:space:]]*Bash\('
assert "at least one scoped Bash(...) pattern is present (it must be able to run tests)" $?

echo ""
echo "=== AC2: commands/test-write.md documents a real stop branch, not unconditional dispatch ==="

grep -qF '### Step 2: Require a test plan' "$CMD"
assert "test-write.md names an explicit 'Require a test plan' step" $?

grep -qF 'stop before dispatching anything' "$CMD"
assert "...and states it stops BEFORE dispatching anything" $?

grep -qF 'even under `bypassPermissions`' "$CMD"
assert "...and the stop holds even under bypassPermissions (autonomous-caller contract)" $?

echo ""
echo "=== AC3: NEGATIVE CONTROL -- a spec with no test plan trips the documented stop check ==="

FIXTURE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/test-writer-contract-fixture.XXXXXX")" || exit 1
trap 'rm -rf "$FIXTURE_DIR"' EXIT

cat > "$FIXTURE_DIR/spec-plan.md" <<'EOF'
# Spec: fixture only
## Test plan
| # | Case | Category | Covers (AC) | Expected | Proof |
|---|------|----------|--------------|----------|-------|
| 1 | x    | happy    | AC-1         | y        | TBD   |
EOF

cat > "$FIXTURE_DIR/spec-no-plan.md" <<'EOF'
# Spec: fixture only
## Acceptance Criteria
- AC-1: x
EOF

# Reimplementation of test-write.md Step 2: a `## Test plan` section must be present.
would_dispatch() { grep -qxF '## Test plan' "$1" && echo yes || echo no; }

[ "$(would_dispatch "$FIXTURE_DIR/spec-no-plan.md")" = "no" ] && RC=0 || RC=1
assert "no-plan fixture trips the stop check (would NOT dispatch)" $RC

[ "$(would_dispatch "$FIXTURE_DIR/spec-plan.md")" = "yes" ] && RC=0 || RC=1
assert "plan fixture passes the same check (would dispatch) -- proves it discriminates" $RC

echo ""
echo "=== Results ==="
echo -e "Passed: ${GREEN}${PASS}${NC} / ${TOTAL}"
if [ "$FAIL" -gt 0 ]; then
  echo -e "Failed: ${RED}${FAIL}${NC}"
  exit 1
else
  echo -e "${GREEN}All test-writer-contract tests passed.${NC}"
  exit 0
fi
