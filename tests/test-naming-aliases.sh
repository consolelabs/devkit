#!/usr/bin/env bash
# shellcheck disable=SC2319 # reason: assert helpers take a status code; rewriting each call is out of scope
# test-naming-aliases.sh -- command, skill, and session verb renames with 0-byte aliases.
#
# Verifies:
#   1. Canonical command and skill files exist with valid frontmatter and are model-invocable.
#   2. Old command and skill files remain as stubs with `disable-model-invocation: true`,
#      naming their canonical target by plugin name (no repo path) with the target file present here.
#   3. `skills` remains a symlink to `.agents/skills`.
#   4. `bin/session usage --help` and `bin/session observe --help` both route to `session-observe`
#      with identical output.
#   5. `docs/reference/FEATURES.md` is fresh and records `[H/I]`/`[I]` for new names and `[H]` for stubs.
#   6. Negative controls: unknown session verb refuses (exit 1); a stub missing
#      `disable-model-invocation: true` or pointing to a missing target file fails validation.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0; TOTAL=0
RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'

assert() {
  local label="$1" rc="$2" detail="${3:-}"
  TOTAL=$((TOTAL + 1))
  if [ "$rc" -eq 0 ]; then
    echo -e "  ${GREEN}PASS${NC} $label"
    PASS=$((PASS + 1))
  else
    echo -e "  ${RED}FAIL${NC} $label${detail:+ ($detail)}"
    FAIL=$((FAIL + 1))
  fi
}

frontmatter_field() { # <file> <key>
  awk -v k="$2" '
    /^---$/ { c++; next }
    c == 1 && index($0, k ":") == 1 { sub("^" k ":[[:space:]]*", ""); print; exit }
    c >= 2 { exit }' "$1"
}

check_stub_file() { # <root> <stub-rel> <new-name> <target-rel>
  local root="$1" stub_rel="$2" new_name="$3" target_rel="$4"
  local f="$root/$stub_rel" dmi hits
  [ -f "$f" ] || { echo "missing stub: $stub_rel"; return 1; }
  dmi="$(frontmatter_field "$f" "disable-model-invocation" | tr -d '[:space:]')"
  [ "$dmi" = "true" ] || { echo "disable-model-invocation != true ($dmi)"; return 1; }
  grep -qF "$new_name" "$f" || { echo "missing target name: $new_name"; return 1; }
  # a stub names the canonical command or skill, never a repo-relative file: an adopter repo has none
  hits="$(stub_paths "$f")"
  [ -z "$hits" ] || { echo "stub points at a repo path: ${hits%%$'\n'*}"; return 1; }
  [ -f "$root/$target_rel" ] || { echo "target file missing on disk: $target_rel"; return 1; }
  return 0
}

stub_paths() { # <file> -> repo-relative path tokens in the body (commands/x, skills/x, anything ending .md)
  awk '/^---$/ { c++; next } c >= 2' "$1" | tr -s '` ()\t' '\n' | grep -E '^(commands|skills|\.agents|docs|lib)/|\.md$' || true
}

TMP="$(mktemp -d "${TMPDIR:-/tmp}/naming-aliases.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

echo "=== Canonical commands and skills ==="
for rel in \
  "commands/final-review.md" \
  "commands/spec-critique.md" \
  ".agents/skills/doc-audit/SKILL.md" \
  ".agents/skills/repo-audit/SKILL.md" \
  ".agents/skills/backlog-audit/SKILL.md"; do
  f="$KIT_DIR/$rel"
  [ -f "$f" ] && [ -s "$f" ]
  assert "$rel exists and is non-empty" $?
  dmi="$(frontmatter_field "$f" "disable-model-invocation" | tr -d '[:space:]')"
  [ "$dmi" != "true" ]
  assert "$rel remains model/intent invocable (disable-model-invocation != true)" $?
done

[ -L "$KIT_DIR/skills" ] && [ "$(readlink "$KIT_DIR/skills")" = ".agents/skills" ]
assert "skills symlink still points to .agents/skills" $?

echo ""
echo "=== Alias stubs (disable-model-invocation: true) ==="
while IFS='|' read -r stub_rel new_name target_rel; do
  [ -n "$stub_rel" ] || continue
  err="$(check_stub_file "$KIT_DIR" "$stub_rel" "$new_name" "$target_rel")"
  assert "$stub_rel aliases $new_name -> $target_rel" $? "$err"
done <<'EOF'
commands/battery.md|/kit:final-review|commands/final-review.md
commands/spec-validate.md|/kit:spec-critique|commands/spec-critique.md
.agents/skills/doc-drift/SKILL.md|kit:doc-audit|skills/doc-audit/SKILL.md
.agents/skills/repo-hygiene/SKILL.md|kit:repo-audit|skills/repo-audit/SKILL.md
.agents/skills/backlog-reconcile/SKILL.md|kit:backlog-audit|skills/backlog-audit/SKILL.md
EOF

echo ""
echo "=== Stubs resolve in an adopter repo with no kit files ==="
ADOPT="$TMP/adopter"; mkdir -p "$ADOPT/.claude/commands" "$ADOPT/.claude/skills"
for rel in commands/battery.md commands/spec-validate.md \
  .agents/skills/doc-drift/SKILL.md .agents/skills/repo-hygiene/SKILL.md .agents/skills/backlog-reconcile/SKILL.md; do
  cp "$KIT_DIR/$rel" "$ADOPT/.claude/stub-$(echo "$rel" | tr '/' '_')"
done
[ ! -e "$ADOPT/commands" ] && [ ! -e "$ADOPT/skills" ] && [ ! -e "$ADOPT/lib" ]
assert "the adopter repo has no commands/, skills/ or lib/ of its own" $?
for f in "$ADOPT"/.claude/stub-*; do
  hits="$(stub_paths "$f")"
  [ -z "$hits" ]
  assert "$(basename "$f") names no file the adopter repo lacks" $? "$hits"
  grep -qE '/kit:[a-z-]+|kit:[a-z-]+' "$f"
  assert "$(basename "$f") names the plugin-namespace target" $?
done
# negative control: the old stub text (Read <repo path>) is caught by the same scan
OLDSTUB="$TMP/old-stub.md"
printf -- '---\ndescription: x\ndisable-model-invocation: true\n---\n\nAlias for `/kit:final-review`. Read `commands/final-review.md` in full and follow it verbatim.\n' > "$OLDSTUB"
[ -n "$(stub_paths "$OLDSTUB")" ]
assert "negative control: the old repo-path stub text is flagged" $?

echo ""
echo "=== Session dispatcher (session usage + session observe alias) ==="
usage_out="$("$KIT_DIR/bin/session" usage --help 2>&1)"; usage_rc=$?
observe_out="$("$KIT_DIR/bin/session" observe --help 2>&1)"; observe_rc=$?
[ "$usage_rc" -eq 0 ] && grep -q 'usage: session-observe' <<<"$usage_out"
assert "bin/session usage --help exits 0 and reaches session-observe" $?
[ "$observe_rc" -eq 0 ] && [ "$usage_out" = "$observe_out" ]
assert "bin/session observe --help matches bin/session usage --help byte for byte" $?

echo ""
echo "=== Feature registry triggers ==="
FEATURES="$KIT_DIR/docs/reference/FEATURES.md"
bash "$KIT_DIR/lib/registry/feature-registry.sh" check "$FEATURES" >/dev/null 2>&1
assert "docs/reference/FEATURES.md passes feature-registry check" $?
grep -qE '^\| `/kit:final-review` \| `\[H/I\]` \|' "$FEATURES"
assert "FEATURES.md lists /kit:final-review as [H/I]" $?
grep -qE '^\| `/kit:battery` \| `\[H\]` \|' "$FEATURES"
assert "FEATURES.md lists /kit:battery stub as [H]" $?
grep -qE '^\| `/kit:spec-critique` \| `\[H/I\]` \|' "$FEATURES"
assert "FEATURES.md lists /kit:spec-critique as [H/I]" $?
grep -qE '^\| `/kit:spec-validate` \| `\[H\]` \|' "$FEATURES"
assert "FEATURES.md lists /kit:spec-validate stub as [H]" $?
for s in doc-audit repo-audit backlog-audit; do
  grep -qE "^\| \`$s\` \| \`\[I\]\` \|" "$FEATURES"
  assert "FEATURES.md lists $s as [I]" $?
done
for s in doc-drift repo-hygiene backlog-reconcile; do
  grep -qE "^\| \`$s\` \| \`\[H\]\` \|" "$FEATURES"
  assert "FEATURES.md lists $s stub as [H]" $?
done

echo ""
echo "=== Negative controls ==="
bogus_out="$("$KIT_DIR/bin/session" bogus-verb 2>&1)"; bogus_rc=$?
[ "$bogus_rc" -eq 1 ] && grep -q 'unknown verb' <<<"$bogus_out"
assert "NC: bin/session bogus-verb refuses with exit 1" $?

mkdir -p "$TMP/nc/commands"
cp "$KIT_DIR/commands/final-review.md" "$TMP/nc/commands/final-review.md"
sed 's/disable-model-invocation: true/disable-model-invocation: false/' "$KIT_DIR/commands/battery.md" > "$TMP/nc/commands/battery-nodmi.md"
err="$(check_stub_file "$TMP/nc" "commands/battery-nodmi.md" "/kit:final-review" "commands/final-review.md" 2>&1)"
rc=$?
[ "$rc" -ne 0 ] && grep -q 'disable-model-invocation' <<<"$err"
assert "NC: stub without disable-model-invocation: true fails check" $? "$err"

cat > "$TMP/nc/commands/battery-missing-target.md" <<'EOF'
---
description: "Alias for /kit:no-such-cmd."
disable-model-invocation: true
---

Renamed to `/kit:no-such-cmd`. Run `/kit:no-such-cmd` now with the same arguments.
EOF
err="$(check_stub_file "$TMP/nc" "commands/battery-missing-target.md" "/kit:no-such-cmd" "commands/no-such-cmd.md" 2>&1)"
rc=$?
[ "$rc" -ne 0 ] && grep -q 'target file missing on disk' <<<"$err"
assert "NC: stub pointing to missing target fails check" $? "$err"

cat > "$TMP/nc/commands/battery-repo-path.md" <<'EOF'
---
description: "Alias for /kit:final-review."
disable-model-invocation: true
---

Alias for `/kit:final-review`. Read `commands/final-review.md` in full and follow it verbatim.
EOF
err="$(check_stub_file "$TMP/nc" "commands/battery-repo-path.md" "/kit:final-review" "commands/final-review.md" 2>&1)"
rc=$?
[ "$rc" -ne 0 ] && grep -q 'stub points at a repo path' <<<"$err"
assert "NC: stub pointing at a repo-relative file fails check" $? "$err"

echo ""
echo "=== Results ==="
echo -e "Passed: ${GREEN}${PASS}${NC} / ${TOTAL}"
if [ "$FAIL" -gt 0 ]; then
  echo -e "Failed: ${RED}${FAIL}${NC}"
  exit 1
else
  echo -e "${GREEN}All naming-aliases tests passed.${NC}"
  exit 0
fi
