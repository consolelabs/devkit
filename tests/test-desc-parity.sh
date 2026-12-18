#!/usr/bin/env bash
# always: every command, skill and agent needs a readable description, whichever file changed
# scans: commands/ agents/ .agents/skills/ integrations/agent-skills/ docs/MANUAL.md
# test-desc-parity.sh -- the frontmatter descriptions agents route by are present, valid and in step.
#
#   1. every command, skill, agent and adapter opens with frontmatter holding one single-line
#      YAML `description:` (double-quoted, or plain with nothing YAML reads as syntax)
#   2. every integrations/agent-skills/kit-<name> description equals commands/<name>.md's
#      (or agents/<name>.md's for an agent-file adapter)
#   3. the command and agent tables of docs/MANUAL.md name exactly the files on disk
set -uo pipefail
# shellcheck source=lib/gardener.sh
source "$(dirname "$0")/lib/gardener.sh"

names() { local f; for f in "$@"; do basename "$f" .md; done | env LC_ALL=C sort; }

same_names() { # <what> <listed> <on disk>
  [ "$2" = "$3" ] && return 0
  env LC_ALL=C comm -23 <(echo "$2") <(echo "$3") | sed "s|^|docs/MANUAL.md: lists a $1 that does not exist: |"
  env LC_ALL=C comm -13 <(echo "$2") <(echo "$3") | sed "s|^|docs/MANUAL.md: $1 table misses: |"
  return 1
}

lint() ( # <root>
  cd "$1" || exit 2
  bad=0
  awk '
    function fail(f, why) { print f ": " why; bad = 1 }
    FNR == 1 { fm = ($0 == "---"); next }
    fm && /^---$/ { closed[FILENAME] = 1; fm = 0; next }
    fm && after && /^[ \t]+[^ \t]/ { fail(FILENAME, "description runs over more than one line") }
    { after = 0 }
    fm && /^description:/ {
      if (FILENAME in desc) fail(FILENAME, "two description lines")
      d = $0; sub(/^description:[ \t]*/, "", d); sub(/[ \t]+$/, "", d)
      desc[FILENAME] = d; after = 1
    }
    END {
      for (i = 1; i < ARGC; i++) {
        f = ARGV[i]; d = desc[f]; plain = d; gsub(/\\./, "", plain)
        if (!(f in closed)) fail(f, "no closed frontmatter block")
        if (d == "" || d ~ /^"[ \t]*"$/) fail(f, "missing or empty description")
        else if (d ~ /^"/) { if (plain !~ /^"[^"]*"$/) fail(f, "badly quoted description") }
        else if (d ~ /^[][{}&*!|>%@`#,?\047-]/ || d ~ /: / || d ~ /:$/ || d ~ / #/) fail(f, "description needs double quotes to be valid YAML")
        if (f ~ /^integrations\//) {
          c = f; sub(/^.*\/kit-/, "commands/", c); sub(/\/SKILL\.md$/, ".md", c); adapters++
          if (!(c in desc)) { a = c; sub(/^commands\//, "agents/", a); if (a in desc) c = a }
          if (d != desc[c]) fail(f, "description differs from " c)
        }
      }
      print (ARGC - 1) " descriptions read, " adapters + 0 " adapters compared"
      exit bad
    }' commands/*.md agents/*.md .agents/skills/*/SKILL.md integrations/agent-skills/kit-*/SKILL.md || bad=1
  # shellcheck disable=SC2016  # the backticks are markdown
  same_names command "$(awk '/^## Command reference/ { on = 1 } /^### / { on = 0 } on && /^\|/' docs/MANUAL.md \
    | grep -oE '`/kit:[a-z-]+`' | tr -d '`' | sed 's|^/kit:||' | env LC_ALL=C sort -u)" "$(names commands/*.md)" || bad=1
  same_names agent "$(awk '/^## / { on = /^## Agents/ } on' docs/MANUAL.md \
    | sed -n 's/^| `\([a-z-]*\)` |.*/\1/p' | env LC_ALL=C sort -u)" "$(names agents/*.md)" || bad=1
  exit "$bad"
)

gardener_start "$@"

TREE=(commands agents .agents/skills integrations/agent-skills docs/MANUAL.md)
fixture "${TREE[@]}"
expect_clean "control: the untouched copy passes"
grep -v '^description:' "$KIT_DIR/agents/advisor.md" > "$T/tree/agents/advisor.md"
expect_red "negative control: a missing description fails" "agents/advisor.md: missing or empty description"
fixture "${TREE[@]}"
sed 's/^description: "/description: "Changed. /' "$KIT_DIR/commands/wrap.md" > "$T/tree/commands/wrap.md"
expect_red "negative control: an adapter out of step with its command fails" "kit-wrap/SKILL.md: description differs from commands/wrap.md"
fixture "${TREE[@]}"
cp "$KIT_DIR/commands/wrap.md" "$T/tree/commands/unlisted.md"
expect_red "negative control: a command the MANUAL index misses fails" "command table misses: unlisted"

gardener_finish
