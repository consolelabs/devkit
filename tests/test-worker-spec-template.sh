#!/usr/bin/env bash
# test-worker-spec-template.sh -- every path the worker spec template names exists in the kit.
# The template (docs/reference/worker-spec-template.md) is pasted into worker specs, so a
# renamed file would send a worker to a missing path. Checks "$K/<path>", `bin/<tool>` and
# `kit-<name> skill` mentions. A <placeholder> path is skipped.
set -uo pipefail

# Physical path: the template's Kit root line uses cd -P, and mktemp -d is symlinked on macOS.
KIT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMPLATE_REL="docs/reference/worker-spec-template.md"
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }
check() { local label="$1"; shift; if "$@"; then ok "$label"; else bad "$label"; fi; }

# template_paths <template>: one repo-relative path per line, placeholders dropped.
template_paths() {
  {
    grep -oE '\$K/[A-Za-z0-9_./-]+' "$1" | sed 's|^\$K/||'
    grep -oE '(^|[^A-Za-z0-9_/])bin/[a-z][a-z-]*' "$1" | sed 's|^[^b]*||'
    grep -oE 'kit-[a-z][a-z-]* skill' "$1" | sed 's|^|integrations/agent-skills/|; s| skill$||'
  } | sort -u
}

# paths_exist <root> <template>: 0 when every named path exists under root; prints each miss.
paths_exist() {
  local p miss=0
  while IFS= read -r p; do
    [ -e "$1/$p" ] || { printf '  missing: %s\n' "$p"; miss=1; }
  done < <(template_paths "$2")
  return "$miss"
}

echo "=== worker-spec-template ==="
T="$(mktemp -d "${TMPDIR:-/tmp}/worker-spec-template.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT

N="$(template_paths "$KIT_DIR/$TEMPLATE_REL" | wc -l | tr -d ' ')"
check "the template names at least 8 kit paths (found $N)" test "$N" -ge 8
check "every path in the template exists in the kit" paths_exist "$KIT_DIR" "$KIT_DIR/$TEMPLATE_REL"

# Control: a copy of the tree holding only the named files; renaming one must fail the check.
R="$T/tree"; mkdir -p "$R"
while IFS= read -r p; do
  mkdir -p "$R/$(dirname "$p")"; cp -R "$KIT_DIR/$p" "$R/$p"
done < <(template_paths "$KIT_DIR/$TEMPLATE_REL")
check "control: the untouched copy passes" paths_exist "$R" "$KIT_DIR/$TEMPLATE_REL"
mv "$R/agents/slop-stripper.md" "$R/agents/slop-stripper.md.renamed"
if out="$(paths_exist "$R" "$KIT_DIR/$TEMPLATE_REL")"; then
  bad "control: a renamed agents/slop-stripper.md fails the check"
else
  case "$out" in *"missing: agents/slop-stripper.md"*) ok "control: a renamed agents/slop-stripper.md fails the check, naming it" ;;
    *) bad "control: failed, but did not name the renamed file: $out" ;; esac
fi

# The order before the PR and the link to this template stand in both workflow files, word for word.
order_section() { awk '/^## /{on = ($0 == "## Order before the PR" || $0 == "## Worker specs")} on' "$1" | sed 's|](docs/|](|'; }
check "docs/WORKFLOW.md carries the order before the PR and the template link of WORKFLOW.md" \
  test "$(order_section "$KIT_DIR/WORKFLOW.md")" = "$(order_section "$KIT_DIR/docs/WORKFLOW.md")"
check "both name the strip before the cross-family check and link the template" \
  test "$(order_section "$KIT_DIR/docs/WORKFLOW.md" | grep -cE 'kit:slop-stripper -> battery|\]\(reference/worker-spec-template\.md\)')" -eq 2

# The kit-root line: resolves K with the kit's bin/ on PATH, and fails closed without it.
KLINE="$(sed -n 's/^Kit root: //p' "$KIT_DIR/$TEMPLATE_REL")"
resolve_k() { # <PATH value> -> prints K, or the failure message
  (cd "$T" && PATH="$1" bash -c "$KLINE"'; printf "%s" "$K"' 2>&1)
}
check "the shared head has a kit-root line" test -n "$KLINE"
check "kit bin/ on PATH: K resolves to the kit root" test "$(resolve_k "$KIT_DIR/bin:/usr/bin:/bin")" = "$KIT_DIR"
out="$(resolve_k "/usr/bin:/bin")"
check "control: no gate on PATH fails closed with the message" test "$out" = "kit bin/ not on PATH"
check "control: no gate on PATH never yields a K" test "$out" != "$T"

check "the shared head carries the Commits and Report lines" \
  sh -c 'grep -q "^Commits: .*Co-Authored-By" "$1" && grep -q "^Report: .*Result card" "$1"' _ "$KIT_DIR/$TEMPLATE_REL"

check "the root WORKFLOW.md links the template" grep -qF "$TEMPLATE_REL" "$KIT_DIR/WORKFLOW.md"

printf '\ntest-worker-spec-template.sh: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
