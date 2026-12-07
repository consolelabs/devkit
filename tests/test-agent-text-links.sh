#!/usr/bin/env bash
# always: deleting or renaming any file can break a path the agent-facing text cites
# test-agent-text-links.sh -- every backticked in-repo path, markdown #heading-anchor,
# and model reference in the agent-facing text is live.
#
# File-path refs are scanned by lib/docdrift/refcheck.sh. Heading anchors (#slug) in
# markdown links are validated against ATX headings outside fenced code blocks in the
# target .md file. Live agent docs are also checked for retired hardcoded model IDs.
# ALLOWED names paths not meant to exist in this repo, each with its reason.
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
LIVE_DOCS=(README.md docs/WORKFLOW.md docs/MANUAL.md docs/README.md "${TEXT[@]}")

lint() { # <root>
  local root="$1" out args=() spec doclist bad=0
  for spec in "${TEXT[@]}"; do args+=(--docs "$spec"); done
  out="$(bash "$KIT_DIR/lib/docdrift/refcheck.sh" scan --repo "$root" "${args[@]}")" || return 2
  # .claude/ is per-repo runtime state (goals, handoffs); YYYY and [date] are templates.
  ALLOWED="$ALLOWED" awk -F'\t' '
    BEGIN { n = split(ENVIRON["ALLOWED"], rows, "\n")
            for (i = 1; i <= n; i++) { split(rows[i], w, " "); allowed[w[1]] = 1 } }
    $1 == "SUMMARY" { checked = $3 + 0; print "agent text: " $2 ", " $3; next }
    $4 in allowed || $4 ~ /^\.claude\// || $4 ~ /YYYY|\[/ { next }
    { print $1 ":" $2 ": dead path `" $4 "`"; dead++ }
    END { if (!checked) print "no path checked: the scan found no agent text"
          exit (dead || !checked) }' <<<"$out" || bad=1

  # Check markdown #heading-anchor fragments and retired hardcoded model IDs in live docs.
  doclist="$(mktemp "${TMPDIR:-/tmp}/gardener-links.XXXXXX")" || return 2
  ( cd "$root" && git ls-files -- "${LIVE_DOCS[@]}" ) > "$doclist"
  awk -v root="$root" -v doclist="$doclist" '
    function parent(p,    i) {
      i = length(p)
      while (i > 0 && substr(p, i, 1) != "/") i--
      return i > 0 ? substr(p, 1, i - 1) : ""
    }
    function norm(p,    n, i, parts, out, k, seg) {
      n = split(p, parts, "/"); k = 0
      for (i = 1; i <= n; i++) {
        seg = parts[i]
        if (seg == "" || seg == ".") continue
        if (seg == "..") { if (k == 0) return ""; k--; continue }
        out[++k] = seg
      }
      seg = ""
      for (i = 1; i <= k; i++) seg = seg (i > 1 ? "/" : "") out[i]
      return seg
    }
    function slugify(h,    s) {
      s = h
      sub(/^#+[ \t]+/, "", s)
      sub(/[ \t]+#+[ \t]*$/, "", s)
      sub(/[ \t]+$/, "", s)
      gsub(/`/, "", s)
      while (match(s, /\[[^]]+\]\([^)]*\)/)) {
        inner = substr(s, RSTART + 1, RLENGTH - 1)
        sub(/\].*$/, "", inner)
        s = substr(s, 1, RSTART - 1) inner substr(s, RSTART + RLENGTH)
      }
      s = tolower(s)
      gsub(/[^a-z0-9 _-]/, "", s)
      gsub(/ /, "-", s)
      return s
    }
    function load_headings(rel,    full, ln, fence, slug, key, c) {
      if (rel in LOADED) return
      LOADED[rel] = 1
      full = root "/" rel
      if (system("test -f \047" full "\047") != 0) return
      EXISTS[rel] = 1
      fence = 0
      while ((getline ln < full) > 0) {
        if (ln ~ /^[ \t]*(```|~~~)/) { fence = !fence; continue }
        if (fence) continue
        if (ln ~ /^#{1,6}[ \t]+/) {
          slug = slugify(ln)
          if (slug == "") continue
          key = rel "\034" slug
          c = SEEN[key] + 0
          SEEN[key] = c + 1
          if (c == 0) HEADINGS[key] = 1
          else HEADINGS[key "-" c] = 1
        }
      }
      close(full)
    }
    BEGIN {
      anchors = 0; dead_anchors = 0; stale_models = 0; docs = 0
      while ((getline doc < doclist) > 0) {
        if (doc == "") continue
        docs++
        full = root "/" doc
        ln_no = 0; fence = 0
        while ((getline line < full) > 0) {
          ln_no++
          if (line ~ /^[ \t]*(```|~~~)/) { fence = !fence; continue }
          if (fence) continue
          low = tolower(line)
          if (match(low, /(claude-3-5-sonnet|claude-3-5-haiku|claude-3-opus|claude-3-haiku|claude-3-sonnet|gpt-4-turbo|gpt-4-32k|gemini-1\.5)/)) {
            printf "%s:%d: retired model id `%s`\n", doc, ln_no, substr(low, RSTART, RLENGTH)
            stale_models++
          }
          rest = line
          while (match(rest, /\]\([^)[:space:]]+#[^)[:space:]]+\)/)) {
            raw = substr(rest, RSTART + 2, RLENGTH - 3)
            rest = substr(rest, RSTART + RLENGTH)
            if (raw ~ /^(https?:|mailto:)/) continue
            if (raw ~ /[<>{}$*]/) continue
            hash = index(raw, "#")
            target = substr(raw, 1, hash - 1)
            frag = tolower(substr(raw, hash + 1))
            if (frag == "") continue
            if (target == "") rel = doc
            else {
              d = parent(doc)
              rel = norm(d == "" ? target : d "/" target)
            }
            if (rel !~ /\.md$/) continue
            load_headings(rel)
            if (!(rel in EXISTS)) continue
            anchors++
            if (!((rel "\034" frag) in HEADINGS)) {
              printf "%s:%d: dead anchor `%s`\n", doc, ln_no, raw
              dead_anchors++
            }
          }
        }
        close(full)
      }
      close(doclist)
      printf "agent anchors/models: %d docs, %d anchors checked, %d dead, %d retired models\n", \
        docs, anchors, dead_anchors, stale_models
      exit (dead_anchors > 0 || stale_models > 0)
    }
  ' || bad=1
  rm -f "$doclist"
  return "$bad"
}

gardener_start "$@"

# An allowance nothing cites any more is a weed itself.
while read -r ref _; do
  (cd "$KIT_DIR" && git grep -qF "\`$ref\`" -- "${TEXT[@]}") || no "stale allowance: $ref is cited nowhere"
done <<<"$ALLOWED"

mkdir -p "$T/tree/docs" "$T/tree/commands"
git -C "$T/tree" init -q --template=
cat > "$T/tree/docs/live.md" <<'EOF'
# Live Doc

## Real Heading

```markdown
## Fenced Heading
```
EOF
# shellcheck disable=SC2016  # reason: the backticks are markdown
printf '%s\n' 'See `docs/live.md`, [section](../docs/live.md#real-heading), `history/2026-10-27:docs/gone.md` and `docs/<slug>.md`.' > "$T/tree/commands/a.md"
git -C "$T/tree" add -A
expect_clean "control: live path, valid anchor, archive pointer and placeholder pass"

# shellcheck disable=SC2016  # reason: the backticks are markdown
printf '%s\n' 'See `docs/research/2099-01-01-missing.md`.' >> "$T/tree/commands/a.md"
# shellcheck disable=SC2016  # reason: the backticks are markdown
expect_red "negative control: a dead path fails with its file and line" \
  'commands/a.md:2: dead path `docs/research/2099-01-01-missing.md`'

# Reset commands/a.md for anchor negative controls.
# shellcheck disable=SC2016  # reason: the backticks are markdown
printf '%s\n' 'See `docs/live.md` and [bad](../docs/live.md#nonexistent-anchor).' > "$T/tree/commands/a.md"
expect_red "negative control: a broken #heading-anchor fails" \
  'commands/a.md:1: dead anchor `../docs/live.md#nonexistent-anchor`'

# shellcheck disable=SC2016  # reason: the backticks are markdown
printf '%s\n' 'See `docs/live.md` and [fenced](../docs/live.md#fenced-heading).' > "$T/tree/commands/a.md"
expect_red "negative control: an anchor inside a fenced code block fails" \
  'commands/a.md:1: dead anchor `../docs/live.md#fenced-heading`'

# shellcheck disable=SC2016  # reason: the backticks are markdown
printf '%s\n' 'See `docs/live.md`. Prefer claude-3-5-sonnet for reviews.' > "$T/tree/commands/a.md"
expect_red "negative control: a retired model ID fails" \
  'commands/a.md:1: retired model id `claude-3-5-sonnet`'

gardener_finish
