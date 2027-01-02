#!/usr/bin/env bash
# always: cheap cross-file parity; a hook manifest or a doc's guard count can drift alone
# scans: hooks/ AGENTS.md .cursor/rules/repokit.mdc docs/reference/agent-runtimes.md docs/reference/hooks.md docs/reference/install.md docs/product/ROADMAP.md docs/product/USER-JOURNEY.md
# test-runtime-manifest-parity.sh -- the four hook manifests wire the same guards.
#
# A guard is a hooks/*.sh of a PreToolUse or Stop command that is no wrapper (anchor-root.sh; the
# Codex hash pins name a guard twice, and agy names one in several rows, so each counts once). hooks/hooks.json is
# the reference set. Every live "N guards" claim must equal the derived count; a line naming one
# event only is held to that event's count. Matchers,
# timeouts and hash pins belong to test-entry-manifests.sh and test-codex-manifest.sh.
set -uo pipefail
# shellcheck source=lib/gardener.sh
source "$(dirname "$0")/lib/gardener.sh"

CLAIMS=(AGENTS.md .cursor/rules/repokit.mdc docs/reference/agent-runtimes.md
  docs/reference/hooks.md docs/reference/install.md docs/product/ROADMAP.md docs/product/USER-JOURNEY.md)

guards() { # <manifest> -> "event guard" lines; agy nests under .devkit and keeps Stop flat
  jq -r '(.devkit // .hooks) | to_entries[] | select(.key == "PreToolUse" or .key == "Stop")
    | .key as $event | .value[] | (.hooks // [.])[] | .command
    | scan("hooks/([a-z-]+)\\.sh")[0] | select(. != "anchor-root") | "\($event) \(.)"' "$1" | env LC_ALL=C sort -u
}

lint() { # <root>
  local want got rt n bad=0 hits
  want="$(guards "$1/hooks/hooks.json")"
  [ -n "$want" ] || { echo "hooks/hooks.json: no guards found"; return 1; }
  n="$(wc -l <<<"$want" | tr -d ' ')"
  echo "claude: $n guards ($(grep -c '^PreToolUse ' <<<"$want") PreToolUse, $(grep -c '^Stop ' <<<"$want") Stop)"
  for rt in codex agy devin; do
    got="$(guards "$1/hooks/$rt-hooks.json")"
    echo "$rt: $(grep -c . <<<"$got") guards"
    [ "$got" = "$want" ] && continue
    bad=1
    env LC_ALL=C comm -23 <(echo "$want") <(echo "$got") | sed "s|^|hooks/$rt-hooks.json: missing |"
    env LC_ALL=C comm -13 <(echo "$want") <(echo "$got") | sed "s|^|hooks/$rt-hooks.json: extra |"
  done
  hits="$(cd "$1" && WANT="$want" awk '
    BEGIN { n = split(ENVIRON["WANT"], rows, "\n"); for (i = 1; i <= n; i++) { split(rows[i], w, " "); per[w[1]]++ } }
    match($0, /[0-9]+ ((hard|shared|PreToolUse and Stop|PreToolUse\/Stop) )*guards/) {
      real = n
      if (/PreToolUse/ && !/Stop/) real = per["PreToolUse"]
      if (/Stop/ && !/PreToolUse/) real = per["Stop"]
      claim = substr($0, RSTART, RLENGTH)
      if (claim + 0 != real) print FILENAME ":" FNR ": claims \"" claim "\", the manifests wire " real
    }' "${CLAIMS[@]}")"
  [ -z "$hits" ] || { echo "$hits"; bad=1; }
  return "$bad"
}

gardener_start "$@"

fixture hooks "${CLAIMS[@]}"
expect_clean "control: the untouched copy passes"
for rt in codex agy devin; do
  fixture hooks "${CLAIMS[@]}"
  jq '(.devkit // .hooks) as $h | (if .devkit then "devkit" else "hooks" end) as $k
    | .[$k].PreToolUse = ($h.PreToolUse | map(.hooks |= map(select(.command | contains("board-row-gate") | not))))' \
    "$KIT_DIR/hooks/$rt-hooks.json" > "$T/tree/hooks/$rt-hooks.json"
  expect_red "negative control: a guard dropped from $rt fails" "hooks/$rt-hooks.json: missing PreToolUse board-row-gate"
done
fixture hooks "${CLAIMS[@]}"
sed 's/enforce [0-9]* PreToolUse/enforce 99 PreToolUse/' "$KIT_DIR/AGENTS.md" > "$T/tree/AGENTS.md"
expect_red "negative control: a wrong guard count in AGENTS.md fails" 'claims "99 PreToolUse/Stop guards"'

gardener_finish
