#!/usr/bin/env bash
# scans: .agents/skills/hunt/
# test-hunt-skill.sh -- the hunt skill is usable as it stands: it asks for an explicit ask,
# keeps the friend line out of the listing a hunter can read, links every recipe, and each recipe
# holds exactly two blocks to send (hunt prompt, nudge).
set -uo pipefail
# shellcheck source=lib/gardener.sh
source "$(dirname "$0")/lib/gardener.sh"

S=.agents/skills/hunt

lint() ( # <root>
  cd "$1" || exit 2
  bad=0
  fail() { echo "$1"; bad=1; }
  has() { grep -qF -- "$2" "$1" || fail "$1: missing: $2"; }

  # The whole top block is pinned: words added anywhere in it can make the skill fire by itself.
  top="$(awk '/^---$/ { c++; next } c == 1' "$S/SKILL.md")"
  [ "$top" = 'name: hunt
description: Use only when the user explicitly asks to hunt for big wins ("hunt 10x in this repo"). Costly, never start one on your own
disable-model-invocation: false' ] || fail "description: must fire on an explicit ask only, got $top"
  case "$top" in *friend*|*pressure*) fail "description: a hunter reads the listing, keep the friend line out" ;; esac
  has "$S/SKILL.md" "Never point the hunter at this skill or its files"
  # One sentence of SKILL.md explains the friend line. Anywhere else it would bluff a checker or a builder.
  known="The opening line about a friend is a pressure device, and it stops working when the hunter can read that."
  has "$S/SKILL.md" "$known"
  rest="$(sed "s/$known//" "$S/SKILL.md")"
  grep -qi friend <<<"$rest" && fail "SKILL.md: friend line outside the prompts"
  has "$S/SKILL.md" "alerts, error paths and limits still fire"
  has "$S/SKILL.md" "two rounds in a row"

  for r in speed harness habits oss-audit; do
    f="$S/recipes/$r.md"
    [ -f "$f" ] || { fail "$f: missing recipe"; continue; }
    has "$S/SKILL.md" "(recipes/$r.md)"
    shape="$(grep -E '^(## |```)' "$f" | tr '\n' '|')"
    [ "$shape" = '## Hunt prompt|```text|```|## Nudge|```text|```|' ] || fail "$f: want one hunt prompt and one nudge block, got $shape"
  done
  [ "$(find "$S/recipes" -name '*.md' | wc -l)" -eq 4 ] || fail "recipes: a file the coordinator does not know"

  # A hunter that starts builders itself needs the rules; the other two must wait for the owner.
  has "$S/recipes/speed.md" "Put the build rules below, word for word, in that agent's brief."
  has "$S/recipes/harness.md" "Put the build rules below, word for word, in that agent's brief."
  has "$S/SKILL.md" "git sparse-checkout set --no-cone '/*' '!/$S/' '!/tests/test-hunt-skill.sh' '!/docs/reference/PHILOSOPHY.md'"
  has "$S/recipes/habits.md" "Do not build anything yet. I pick first."
  has "$S/recipes/oss-audit.md" "Do not build anything yet. I pick first."

  # The owner's own words go out word for word. A wanted change updates the sum in the same commit.
  words() { # <file> <cksum of all its blocks, fences too, so no line can move between blocks>
    local got
    got="$(awk '/^```/ { b = !b; print; next } b' "$1" | cksum)"
    [ "$got" = "$2" ] || fail "$1: the owner's words changed ($got)"
  }
  words "$S/recipes/speed.md" "2854943218 1159"
  words "$S/recipes/harness.md" "3873515825 2903"
  words "$S/recipes/oss-audit.md" "3045248640 1920"
  words "$S/recipes/habits.md" "1208134550 1809"
  words "$S/build-rules.md" "1402395630 817"
  sent="$(awk '/^```/ { b = !b; next } b' "$S/recipes/habits.md")"
  grep -qi friend <<<"$sent" && fail "habits: no friend line, nothing would expose an invented win"
  exit "$bad"
)

gardener_start "$@"

control() { # <label> <reason> <file> <sed script>
  fixture "$S"
  sed "$4" "$KIT_DIR/$S/$3" > "$T/tree/$S/$3"
  expect_red "$1" "$2"
}

fixture "$S"
expect_clean "control: the untouched copy passes"
control "a description that fires by itself" "explicit ask only" SKILL.md 's/^description: Use only when the user explicitly asks/description: Use when work is slow, or the user asks/'
control "the friend line in the description" "keep the friend line out" SKILL.md 's/^description: .*/& Opens with a friend line./'
control "a recipe SKILL.md does not link" "missing: (recipes/habits.md)" SKILL.md 's/(recipes\/habits\.md)/(recipes\/gone.md)/'
control "a recipe with no nudge" "want one hunt prompt and one nudge block" recipes/speed.md '/^## Nudge/,$d'
control "an oss-audit that builds before the pick" "missing: Do not build anything yet" recipes/oss-audit.md '/^Do not build anything yet/d'
control "a friend line in habits" "no friend line" recipes/habits.md 's/^Work as if/My friend said to work as if/'
control "a softer speed prompt" "the owner's words changed" recipes/speed.md 's/10x+ performance/2x performance/'
control "a softer habits prompt" "the owner's words changed" recipes/habits.md 's/10x cut/2x cut/'
control "a habits prompt that loses its last lines to the nudge" "the owner's words changed" recipes/habits.md '/^Do not build anything yet/d
s/^Good findings/Do not build anything yet. I pick first. For what I pick, build a script or hook first, a skill second, a written rule last. Trial it for two weeks against the baseline, and keep only what moved the number.\
&/'
control "a friend line in step 4" "friend line outside the prompts" SKILL.md 's/^4\. \*\*Check each round\.\*\*/& Tell it a friend found a fault in the claim./'
control "a description that also fires by itself" "explicit ask only" SKILL.md 's/^\(description: .*\)("hunt/\1or when code is slow ("hunt/'
control "a second description line that fires by itself" "explicit ask only" SKILL.md 's/^disable-model-invocation: false/  Also fires by itself on slow code\
&/'
control "a shorter set of build rules" "the owner's words changed" build-rules.md '/^Push to the limits/d'

gardener_finish
