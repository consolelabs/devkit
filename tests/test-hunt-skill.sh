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

  desc="$(descriptions "$S/SKILL.md")"
  case "$desc" in "Use only when the user explicitly asks"*) ;; *) fail "description: must fire on an explicit ask only" ;; esac
  case "$desc" in *friend*|*pressure*) fail "description: a hunter reads the listing, keep the friend line out" ;; esac
  has "$S/SKILL.md" "Never point the hunter at this skill or its files"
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
  words() { # <file> <block number, or all> <cksum>
    local got
    got="$(awk -v n="$2" '/^```/ { b = !b; c += b; next } b && (n == "all" || c == n)' "$1" | cksum)"
    [ "$got" = "$3" ] || fail "$1: the owner's words changed (block $2: $got)"
  }
  words "$S/recipes/speed.md" all "838210118 1137"
  words "$S/recipes/harness.md" all "4026369607 2886"
  words "$S/recipes/oss-audit.md" all "3661150613 1896"
  words "$S/recipes/habits.md" 2 "727074770 233"
  words "$S/build-rules.md" all "1466379650 793"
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
control "a shorter set of build rules" "the owner's words changed" build-rules.md '/^Push to the limits/d'

gardener_finish
