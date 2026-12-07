#!/usr/bin/env bash
# always: any description edit spends the listing every session loads
# test-listing-budget.sh -- caps the command, skill and agent listing injected into every session.
#
# Cost = the bytes of each frontmatter description plus 20 bytes of listing overhead per entry.
# Over the ceiling: shorten a description. Raising CEILING is a decision to spend every
# session's context, so say why in the commit.
set -uo pipefail
# shellcheck source=lib/gardener.sh
source "$(dirname "$0")/lib/gardener.sh"

CEILING=26500
OVERHEAD=20

lint() ( # <root>
  cd "$1" || exit 2
  total=0
  measure() { # <label> <file>...
    local label="$1" text entries bytes
    shift
    text="$(descriptions "$@" | sed -e 's/^"\(.*\)"$/\1/' -e 's/\\"/"/g')"
    entries="$(grep -c . <<<"$text")"
    bytes=$(($(tr -d '\n' <<<"$text" | wc -c) + entries * OVERHEAD))
    echo "$label: $entries entries, $bytes B"
    total=$((total + bytes))
  }
  measure commands commands/*.md
  measure skills .agents/skills/*/SKILL.md
  measure agents agents/*.md
  echo "listing: $total B of $CEILING B"
  [ "$total" -le "$CEILING" ] || { echo "listing budget exceeded by $((total - CEILING)) B"; exit 1; }
)

gardener_start "$@"

fixture commands agents .agents/skills
expect_clean "control: the untouched copy passes"
{ printf -- '---\ndescription: '; head -c 3000 /dev/zero | tr '\0' x; printf '\n---\n'; } > "$T/tree/commands/bloat.md"
expect_red "negative control: one 3,000-byte description fails" "listing budget exceeded by"

gardener_finish
