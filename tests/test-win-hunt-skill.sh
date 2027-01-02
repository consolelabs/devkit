#!/usr/bin/env bash
# scans: .agents/skills/win-hunt/
# test-win-hunt-skill.sh -- the win-hunt skill is usable as it stands: it asks for an explicit ask,
# keeps the friend line out of the listing a hunter can read, links every recipe, and each recipe
# holds exactly two blocks to send (hunt prompt, nudge).
set -uo pipefail
# shellcheck source=lib/gardener.sh
source "$(dirname "$0")/lib/gardener.sh"

S=.agents/skills/win-hunt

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

  for r in speed habits oss-audit; do
    f="$S/recipes/$r.md"
    [ -f "$f" ] || { fail "$f: missing recipe"; continue; }
    has "$S/SKILL.md" "(recipes/$r.md)"
    shape="$(grep -E '^(## |```)' "$f" | tr '\n' '|')"
    [ "$shape" = '## Hunt prompt|```text|```|## Nudge|```text|```|' ] || fail "$f: want one hunt prompt and one nudge block, got $shape"
  done
  [ "$(find "$S/recipes" -type f | wc -l)" -eq 3 ] || fail "recipes: a file the coordinator does not know"

  # The hunter that starts builders itself needs the rules; the other two must wait for the owner.
  has "$S/recipes/speed.md" "Put the build rules below, word for word, in that agent's brief."
  has "$S/recipes/habits.md" "Do not build anything yet. I pick first."
  has "$S/recipes/oss-audit.md" "Do not build anything yet. I pick first."
  has "$S/build-rules.md" "Reject workarounds, embrace the pain, and fix root causes."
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

gardener_finish
