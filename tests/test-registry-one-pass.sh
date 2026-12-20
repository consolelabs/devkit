#!/usr/bin/env bash
# test-registry-one-pass.sh -- the one-pass reference matcher of lib/registry/feature-registry.sh.
# `refs` answers every feature's Specs, Tests and Dispatched-by cell from one awk pass
# over the corpus (the committed `generate` output carries only Dispatched-by). These cases pin the exact-token semantics that pass must keep (hyphen is a
# token character, case matters, the boundary is the line start or any non-token character),
# the cell formatting (alphabetical, `+more` past three, SPEC numbers in version order), and that
# a regex-bearing token (`foo.sh`, `foo run`) still matches. Each case drives a COPY of the
# generator in a throwaway tree, so the whole suite stays well under a second.
# Every temp dir this suite makes lives under one root, removed on exit (a suite that forgot its own cleanup left them in the host temp dir).
TEST_TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit-suite.XXXXXX")" || exit 1
trap 'rm -rf "${TEST_TMP_ROOT:?}"' EXIT
export TMPDIR="$TEST_TMP_ROOT"
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "NOT ok - $1"; }
REG="lib/registry/feature-registry.sh"

D="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
mkdir -p "$D/lib/registry" "$D/lib/x/tests" "$D/commands" "$D/agents" "$D/skills/sk" "$D/hooks" "$D/docs/specs" "$D/tests"
cp "$KIT/$REG" "$D/$REG"
stub() { printf -- '---\ndescription: a stub\n---\nbody\n'; }
stub > "$D/commands/review.md"; stub > "$D/commands/review-team.md"
stub > "$D/agents/scanner.md"
stub > "$D/skills/sk/SKILL.md"
printf '#!/bin/bash\n# hk.sh -- a stub hook\nbash lib/x/foo.sh\n' > "$D/hooks/hk.sh"
printf '{"hooks":{}}\n' > "$D/hooks/hooks.json"
printf '{}\n' > "$D/settings.json"
printf '#!/usr/bin/env bash\n# kit-verb: foo run | runs foo\n' > "$D/lib/x/foo.sh"

gen() { ( cd "$D" && bash "$REG" refs "$D/out.md" ); }
gen_committed() { ( cd "$D" && bash "$REG" generate "$1" ); }
row() { grep -F "$1" "$D/out.md"; } # the table row carrying the given label

# 1. hyphen is a token character: `review` never matches inside `review-team`
printf 'only review-team is named here.\n' > "$D/docs/specs/SPEC-5-a.md"
gen
[ "$(row '`/kit:review` ')" = '| `/kit:review` | `[H/I]` | a stub | - | - |' ] \
  && ok "1 review does not match inside review-team" || { no "1 hyphen boundary"; row '`/kit:review` '; }
row '`/kit:review-team` ' | grep -qF '| SPEC-5 | - |' \
  && ok "1b review-team matches itself" || no "1b review-team matches itself"

# 2. boundaries: line start/end and punctuation match; a letter, digit, underscore or hyphen neighbour does not
printf 'xreview\nreview_x\nreview9\nREVIEW\n' > "$D/docs/specs/SPEC-6-near.md"
gen
row '`/kit:review` ' | grep -qF '| - | - |' \
  && ok "2 near-misses and wrong case do not match" || { no "2 near-misses"; row '`/kit:review` '; }
printf 'review\n(review)\n' > "$D/docs/specs/SPEC-6-near.md"
gen
row '`/kit:review` ' | grep -qF '| SPEC-6 | - |' \
  && ok "2b line-start and parenthesis neighbours match" || no "2b line-start and parenthesis neighbours"

# 3. SPEC numbers sort as versions and cap at three
for n in 100 2 10 9; do printf 'review\n' > "$D/docs/specs/SPEC-$n-v.md"; done
gen
row '`/kit:review` ' | grep -qF '| SPEC-2, SPEC-6, SPEC-9 +more | - |' \
  && ok "3 specs sort by number, three shown, +more for the rest" || { no "3 spec ordering"; row '`/kit:review` '; }

# 4. tests: bytewise order (uppercase first), basename dedupe across dirs, +more cap
for f in test-b.sh test-a.sh test-Z.sh test-c.sh; do printf 'review\n' > "$D/tests/$f"; done
printf 'review\n' > "$D/lib/x/tests/test-a.sh"
gen
row '`/kit:review` ' | grep -qF '| test-Z.sh, test-a.sh, test-b.sh +more |' \
  && ok "4 tests sorted bytewise, deduped by basename, +more" || { no "4 tests cell"; row '`/kit:review` '; }

# 5. agent Dispatched-by: command and skill names, skills marked, sorted bytewise
printf 'dispatches scanner\n' > "$D/commands/review.md"
printf 'uses scanner\n' > "$D/skills/sk/SKILL.md"
gen
row '`scanner` ' | grep -qF '| review, sk (skill) |' \
  && ok "5 dispatched-by lists commands and skills" || { no "5 dispatched-by"; row '`scanner` '; }

# 6. verb: regex-bearing tokens (foo.sh, "foo run") match; a hook that calls the script counts its tests
printf 'foo.sh here\n' > "$D/tests/test-d.sh"
printf 'the foo run verb\n' > "$D/docs/specs/SPEC-7-v.md"
printf 'foo.shx is a different word\n' > "$D/tests/test-e.sh"
printf 'hk.sh is wired\n' > "$D/tests/test-f.sh"
gen
V="$(row '`foo run` ')"
case "$V" in
  *'| SPEC-7 | test-d.sh, test-f.sh |') ok "6 verb matches by script name, verb name and calling hook; foo.shx does not" ;;
  *) no "6 verb cells"; echo "$V" ;;
esac

# 7. determinism: a second run is byte-identical
cp "$D/out.md" "$D/out1.md"; gen
cmp -s "$D/out.md" "$D/out1.md" && ok "7 double run byte-identical" || no "7 double run"

# 8. the committed projection carries no Specs or Tests column, so test and spec edits cannot
#    drift it (the cause of the merge collisions); adding or removing a command MUST still
#    fail `check` RED.
gen_committed "$D/features.md"
grep -qE '\| (Specs|Tests) \|' "$D/features.md" \
  && no "8 the committed projection must not carry Specs or Tests columns" \
  || ok "8 committed projection has no Specs or Tests column"
row_c() { grep -F "$1" "$D/features.md"; }
case "$(row_c '`scanner` ')" in
  *'| review, sk (skill) |'*) ok "8 committed projection still carries Dispatched-by" ;;
  *) no "8 committed Dispatched-by" ;;
esac
printf 'review\n' > "$D/tests/test-z-extra.sh"
printf 'review\n' > "$D/docs/specs/SPEC-8-extra.md"
( cd "$D" && bash "$REG" check "$D/features.md" >/dev/null 2>&1 ) \
  && ok "8a adding a test and a spec naming a feature causes zero FEATURES.md drift" \
  || no "8a adding a test or a spec should not drift FEATURES.md"
stub > "$D/commands/brand-new.md"
( cd "$D" && bash "$REG" check "$D/features.md" >/dev/null 2>&1 ) \
  && no "8b adding a new command must fail check RED" \
  || ok "8b negative control: adding a new command still fails check RED"
rm -f "$D/commands/brand-new.md"
rm -f "$D/commands/review-team.md"
( cd "$D" && bash "$REG" check "$D/features.md" >/dev/null 2>&1 ) \
  && no "8c removing a command must fail check RED" \
  || ok "8c negative control: removing a command still fails check RED"
stub > "$D/commands/review-team.md"
printf '\n| `broken` | `[X]` | hand-edited row |\n' >> "$D/features.md"
( cd "$D" && bash "$REG" check "$D/features.md" >/dev/null 2>&1 ) \
  && no "8d hand-edited row must fail check RED" \
  || ok "8d negative control: breaking a row still fails check RED"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
