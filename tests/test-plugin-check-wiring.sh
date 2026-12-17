#!/usr/bin/env bash
# test-plugin-check-wiring.sh -- `plugin-check wiring` flags a settings hook whose script is
# missing and a kit hook wired both by settings and by the installed kit plugin.
# Hermetic: HOME and CC_PLUGINS_DIR point at a temp dir; the real settings are never read.
#
# Run: bash tests/test-plugin-check-wiring.sh
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
PC="$KIT/bin/plugin-check"

PASS=0; FAIL=0
ok() { echo "  ok: $1"; PASS=$((PASS+1)); }
no() { echo "  FAIL: $1" >&2; FAIL=$((FAIL+1)); }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pc-wiring.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home"; mkdir -p "$HOME/.claude/plugins"
export CC_PLUGINS_DIR="$HOME/.claude/plugins"
PROJ="$WORK/proj"; mkdir -p "$PROJ/.claude" "$PROJ/scripts"
touch "$PROJ/scripts/live.sh"; mkdir -p "$HOME/devkit/hooks"; touch "$HOME/devkit/hooks/citation-guard.sh"

settings() { # settings <file> <command>
  jq -n --arg c "$2" '{hooks:{Stop:[{hooks:[{type:"command",command:$c}]}]}}' > "$1"
}

run() { out="$("$PC" wiring "$@" 2>&1)"; rc=$?; }

echo "== dead path =="
settings "$PROJ/.claude/settings.json" 'bash "$HOME/.claude/dwarves-kit/hooks/session-state-save.sh"'
run "$PROJ/.claude/settings.json"
[ "$rc" = 1 ] && ok "dead \$HOME path exits 1" || no "dead path exit was $rc"
grep -q "DEAD" <<<"$out" && grep -q "$PROJ/.claude/settings.json" <<<"$out" && grep -q "session-state-save.sh" <<<"$out" \
  && ok "names the file and the script" || no "output did not name file and script: $out"
grep -q "\[Stop\]" <<<"$out" && ok "names the event" || no "output did not name the event"

echo "== dead \$CLAUDE_PROJECT_DIR path =="
settings "$PROJ/.claude/settings.json" 'bash "$CLAUDE_PROJECT_DIR/scripts/missing.sh"'
run "$PROJ/.claude/settings.json"
[ "$rc" = 1 ] && grep -q "scripts/missing.sh" <<<"$out" && ok "project-dir path resolved and flagged" || no "project-dir dead path not flagged: $out"

echo "== negative control: live path exits 0 =="
settings "$PROJ/.claude/settings.json" 'bash "$CLAUDE_PROJECT_DIR/scripts/live.sh"'
run "$PROJ/.claude/settings.json"
[ "$rc" = 0 ] && ok "live \$CLAUDE_PROJECT_DIR path exits 0" || no "live path exit was $rc: $out"
settings "$PROJ/.claude/settings.json" "bash \"\$HOME/devkit/hooks/citation-guard.sh\""
run "$PROJ/.claude/settings.json"
[ "$rc" = 0 ] && ok "live \$HOME path exits 0 when the kit plugin is not installed" || no "live \$HOME path exit was $rc: $out"

echo "== unresolved variable is skipped, never called dead =="
settings "$PROJ/.claude/settings.json" 'bash "${SOME_OTHER_VAR}/x/y.sh"'
run "$PROJ/.claude/settings.json"
[ "$rc" = 0 ] && ok "unresolved variable path exits 0" || no "unresolved variable exit was $rc: $out"

echo "== doubled kit hook =="
jq -n '{plugins:{"kit@devkit":[{version:"2.4.0"}]}}' > "$CC_PLUGINS_DIR/installed_plugins.json"
settings "$PROJ/.claude/settings.json" "bash \"\$HOME/devkit/hooks/citation-guard.sh\""
run "$PROJ/.claude/settings.json"
[ "$rc" = 1 ] && grep -q "DOUBLED" <<<"$out" && grep -q "citation-guard.sh" <<<"$out" && grep -q "$PROJ/.claude/settings.json" <<<"$out" \
  && ok "kit hook wired by settings and plugin exits 1, names file and hook" || no "doubled hook not flagged: rc=$rc $out"

echo "== negative control: a non-kit hook next to the plugin exits 0 =="
settings "$PROJ/.claude/settings.json" 'bash "$CLAUDE_PROJECT_DIR/scripts/live.sh"'
run "$PROJ/.claude/settings.json"
[ "$rc" = 0 ] && ok "own script with the plugin installed exits 0" || no "own script exit was $rc: $out"

echo "== bad input =="
echo '{ not json' > "$PROJ/.claude/settings.local.json"
run "$PROJ/.claude/settings.local.json"
[ "$rc" = 1 ] && grep -q UNREADABLE <<<"$out" && ok "invalid JSON exits 1, not a silent pass" || no "invalid JSON exit was $rc"
run "$WORK/nope.json"
[ "$rc" = 1 ] && ok "missing file exits 1" || no "missing file exit was $rc"

echo "== default files =="
settings "$PROJ/.claude/settings.json" 'bash "$HOME/gone/hook.sh"'
rm -f "$PROJ/.claude/settings.local.json"
out="$(cd "$PROJ" && "$PC" wiring 2>&1)"; rc=$?
[ "$rc" = 1 ] && grep -q "gone/hook.sh" <<<"$out" && ok "no args reads ./.claude/settings.json" || no "default file not read: rc=$rc $out"

echo
if [ "$FAIL" -gt 0 ]; then echo "test-plugin-check-wiring: $PASS passed, $FAIL FAILED" >&2; exit 1; fi
echo "test-plugin-check-wiring: all $PASS passed"
