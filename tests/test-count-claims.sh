#!/usr/bin/env bash
# always: adding or removing any command, skill, hook or agent can make a live count stale
# scans: AGENTS.md CLAUDE.md WORKFLOW.md README.md docs/WORKFLOW.md docs/MANUAL.md docs/README.md docs/product/ hooks/hooks.json commands/ agents/ .agents/skills/
# test-count-claims.sh -- a live doc that says "N commands|skills|hooks|agents" says the real N.
#
# A sentence that carries an ISO date on the same line is a dated record and is exempt. Dated
# folders (docs/specs, decisions, verification, retro) are not scanned at all.
set -uo pipefail
# shellcheck source=lib/gardener.sh
source "$(dirname "$0")/lib/gardener.sh"

lint() ( # <root>
  cd "$1" || exit 2
  count() { [ -e "$1" ] || set --; echo $#; }
  commands="$(count commands/*.md)"; skills="$(count .agents/skills/*/SKILL.md)"; agents="$(count agents/*.md)"
  hooks="$(jq -r '[.hooks[][].hooks[].command | [scan("hooks/([a-z-]+)\\.sh")[0]] | last] | unique | length' hooks/hooks.json)"
  echo "on disk: $commands commands, $skills skills, $hooks hooks, $agents agents"
  awk -v commands="$commands" -v skills="$skills" -v hooks="$hooks" -v agents="$agents" '
    BEGIN { real["commands"] = commands; real["skills"] = skills; real["hooks"] = hooks; real["agents"] = agents }
    { n = split($0, sentence, /[.;] /)
      for (i = 1; i <= n; i++) {
        rest = " " sentence[i] " "
        if (rest ~ /20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]/) continue
        while (match(rest, /[^0-9A-Za-z_][0-9]+ (commands|skills|hooks|agents)[^0-9A-Za-z_]/)) {
          split(substr(rest, RSTART + 1, RLENGTH - 2), claim, " ")
          rest = substr(rest, RSTART + RLENGTH - 1)
          if (claim[1] + 0 == real[claim[2]] + 0) continue
          print FILENAME ":" FNR ": claims " claim[1] " " claim[2] ", disk has " real[claim[2]] \
            " (fix it, date the sentence, or spell out a number that is not an inventory)"
          bad = 1
        } } }
    END { exit bad }' AGENTS.md CLAUDE.md WORKFLOW.md README.md docs/WORKFLOW.md docs/MANUAL.md docs/README.md docs/product/*.md
)

gardener_start "$@"

TREE=(AGENTS.md CLAUDE.md WORKFLOW.md README.md docs/WORKFLOW.md docs/MANUAL.md docs/README.md docs/product
  hooks/hooks.json commands agents .agents/skills)
fixture "${TREE[@]}"
echo 'The 2026-07-04 audit found 99 commands.' >> "$T/tree/README.md"
expect_clean "control: the copy passes, a dated count included"
echo 'The kit ships 99 commands.' >> "$T/tree/README.md"
expect_red "negative control: a wrong live count fails" ': claims 99 commands, disk has '

gardener_finish
