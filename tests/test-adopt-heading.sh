#!/usr/bin/env bash
# The managed loader can sit between two consumer-owned sections.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
# HOME and the XDG dirs are throwaway too: adopt runs kit-migrate, which writes under the state dir.
export KIT_CONFIG_OPERATOR="$work/config" CLAUDE_DIR="$work/home" HOME="$work/host" \
  XDG_STATE_HOME="$work/host/.local/state" XDG_CACHE_HOME="$work/host/.cache" XDG_CONFIG_HOME="$work/host/.config"
mkdir "$KIT_CONFIG_OPERATOR" "$CLAUDE_DIR" "$HOME"
git init --template= -q "$work/repo"
loader="$work/repo/CLAUDE.md"
bash lib/adopt.sh "$work/repo" >/dev/null
if [ "$(grep -cxF '## Operating layer (devkit)' "$loader")" != 1 ] ||
   grep -F 'dwarves-kit' "$loader" "$work/repo/AGENTS.md" "$work/repo/WORKFLOW.md" "$work/repo/docs/verification/README.md"; then
  echo 'FAIL: fresh adopt must use devkit'
  exit 1
fi
echo 'ok - fresh adopt uses devkit'

# No final newline in the consumer footer. Compare the entire file, including block position.
{ printf '# Local rules\n'; cat "$loader"; printf '\n## Local notes\nKeep me'; } > "$work/expected"
sed 's/^## Operating layer (devkit)$/## Operating layer (dwarves-kit)/' "$loader" > "$work/legacy"
{ printf '# Local rules\n'; cat "$work/legacy"; printf '\n## Local notes\nKeep me'; } > "$loader"
grep -Fx '## Operating layer (dwarves-kit)' "$loader" >/dev/null
bash lib/adopt.sh --refresh "$work/repo" >/dev/null
cmp -s "$work/expected" "$loader" || { echo 'FAIL: legacy refresh must replace one heading in place'; exit 1; }
echo 'ok - legacy refresh replaces one heading in place'
bash lib/adopt.sh --refresh "$work/repo" >/dev/null
cmp -s "$work/expected" "$loader" || { echo 'FAIL: devkit refresh changed the loader'; exit 1; }
echo 'ok - devkit refresh is byte-identical'
