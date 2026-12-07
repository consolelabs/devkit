#!/usr/bin/env bash
# always: deleting or renaming any file can break a path the agent-facing text cites
# test-agent-text-links.sh -- every backticked in-repo path in the agent-facing text resolves.
#
# The scanner is lib/docdrift/refcheck.sh, which already skips URLs, placeholders, fenced code,
# other repos' paths and `history/<tag>:<path>` archive pointers. This lint points it at the
# text agents load and turns a dead ref into a failure. ALLOWED names the paths that are not
# meant to exist in this repo, each with its reason.
set -uo pipefail
# shellcheck source=lib/gardener.sh
source "$(dirname "$0")/lib/gardener.sh"

ALLOWED='docs/briefs/DECISION-BRIEF.md consumer repo: legacy brief name
docs/briefs/CONTEXT.md consumer repo: legacy context name
docs/CHECKLIST.md consumer repo: feature-map output
docs/PORT-CHECKLIST.md consumer repo: feature-map output
.github/PULL_REQUEST_TEMPLATE.md consumer repo: either case; dead here only on a case-sensitive disk
docs/QUALITY.md consumer repo: written by grill
docs/adr/ consumer repo: read when present
docs/system-design-style.html consumer repo: optional style fragment
docs/verification/explain-command/ output folder, made on first use
tests/known-failures.txt consumer repo: tiered verification list
commands/test-harden.md optional command, used only when present
docs/notes/x.md example path
lib/stats/skill/ removed folder, named as history
examples/marketplace/ relative to lib/system-design/
examples/marketplace-c4/ relative to lib/system-design/
skills/subagent-driven-development/code-quality-reviewer-prompt.md upstream: superpowers
skills/subagent-driven-development/spec-reviewer-prompt.md upstream: superpowers
skills/receiving-code-review/SKILL.md upstream: superpowers
agents/gsd-doc-verifier.md upstream: GSD
agents/gsd-integration-checker.md upstream: GSD
skills/engineering/deslop upstream: az-skills'

TEXT=(AGENTS.md CLAUDE.md WORKFLOW.md ':(glob)commands/*.md' ':(glob)agents/*.md' ':(glob).agents/skills/*/SKILL.md')

lint() { # <root>
  local out args=() spec
  for spec in "${TEXT[@]}"; do args+=(--docs "$spec"); done
  out="$(bash "$KIT_DIR/lib/docdrift/refcheck.sh" scan --repo "$1" "${args[@]}")" || return 2
  # .claude/ is per-repo runtime state (goals, handoffs); YYYY and [date] are templates.
  ALLOWED="$ALLOWED" awk -F'\t' '
    BEGIN { n = split(ENVIRON["ALLOWED"], rows, "\n")
            for (i = 1; i <= n; i++) { split(rows[i], w, " "); allowed[w[1]] = 1 } }
    $1 == "SUMMARY" { checked = $3 + 0; print "agent text: " $2 ", " $3; next }
    $4 in allowed || $4 ~ /^\.claude\// || $4 ~ /YYYY|\[/ { next }
    { print $1 ":" $2 ": dead path `" $4 "`"; dead++ }
    END { if (!checked) print "no path checked: the scan found no agent text"
          exit (dead || !checked) }' <<<"$out"
}

gardener_start "$@"

# An allowance nothing cites any more is a weed itself.
while read -r ref _; do
  (cd "$KIT_DIR" && git grep -qF "\`$ref\`" -- "${TEXT[@]}") || no "stale allowance: $ref is cited nowhere"
done <<<"$ALLOWED"

mkdir -p "$T/tree/docs" "$T/tree/commands"
git -C "$T/tree" init -q --template=
echo x > "$T/tree/docs/live.md"
# shellcheck disable=SC2016  # the backticks are markdown
printf '%s\n' 'See `docs/live.md`, `history/2026-10-27:docs/gone.md` and `docs/<slug>.md`.' > "$T/tree/commands/a.md"
git -C "$T/tree" add -A
expect_clean "control: a live path, an archive pointer and a placeholder pass"
# shellcheck disable=SC2016
echo 'See `docs/research/2099-01-01-missing.md`.' >> "$T/tree/commands/a.md"
# shellcheck disable=SC2016
expect_red "negative control: a dead path fails with its file and line" \
  'commands/a.md:2: dead path `docs/research/2099-01-01-missing.md`'

gardener_finish
