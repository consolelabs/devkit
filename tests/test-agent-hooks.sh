#!/usr/bin/env bash
# test-agent-hooks.sh -- bin/agent-hooks check and install, on fixture configs only.
# Never reads or writes the host's ~/.gemini, ~/.config/devin, ~/.codex or ~/.claude:
# HOME and every config override point into a temp dir.
set -uo pipefail
KIT_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
AH="$KIT_DIR/bin/agent-hooks"

PASS=0; FAIL=0
ok()  { echo "  ok: $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $1" >&2; FAIL=$((FAIL+1)); }
assert_true() { if [ "$2" = "0" ]; then ok "$1"; else bad "$1"; fi; }
has() { grep -qF -- "$2" <<<"$1"; echo $?; }

T="$(mktemp -d "${TMPDIR:-/tmp}/agent-hooks.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" CLAUDE_CONFIG_DIR="$T/home/.claude" CODEX_HOME="$T/home/.codex"
export AGENT_HOOKS_BUILD=0 # the build has its own test, tests/test-agy-gate.sh
export AGY_HOOKS_CONFIG="$T/agy.json" DEVIN_CONFIG="$T/devin.json"
unset DEVKIT_ROOT
mkdir -p "$HOME"
sha() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1 || sha256sum "$1" | cut -d' ' -f1; }
nbak() { find "$T" -maxdepth 1 -name "$1.bak.*" | wc -l | tr -d ' '; }

# The Orca status key and an unrelated house key, as on a real host.
cat > "$AGY_HOOKS_CONFIG" <<'EOF'
{
  "house-guards": {"PreToolUse": [{"matcher": "run_command", "hooks": [{"type": "command", "command": "house-guard.sh"}]}]},
  "orca-status": {"Stop": [{"type": "command", "command": "orca-agent-hook.sh stop"}]}
}
EOF

echo "== install agy: adds the devkit key, keeps every other key =="
out="$("$AH" install --runtime agy --root "$KIT_DIR" 2>&1)"; rc=$?
assert_true "install exits 0" "$rc"
assert_true "install prints a unified diff" "$(has "$out" '+++ ')"
assert_true "install writes a backup first" "$([ "$(nbak agy.json)" = 1 ] && echo 0 || echo 1)"
assert_true "orca-status key kept as is" "$(jq -e '."orca-status".Stop[0].command == "orca-agent-hook.sh stop"' "$AGY_HOOKS_CONFIG" >/dev/null && echo 0 || echo 1)"
assert_true "house-guards key kept as is" "$(jq -e '."house-guards".PreToolUse[0].hooks[0].command == "house-guard.sh"' "$AGY_HOOKS_CONFIG" >/dev/null && echo 0 || echo 1)"
want="$(jq -c --arg r "$KIT_DIR" 'walk(if type == "string" then gsub("\\$DEVKIT_ROOT"; $r) else . end) | .devkit' "$KIT_DIR/hooks/agy-hooks.json")"
assert_true "devkit key equals the manifest with DEVKIT_ROOT expanded" "$([ "$(jq -c .devkit "$AGY_HOOKS_CONFIG")" = "$want" ] && echo 0 || echo 1)"

echo "== install agy again: idempotent =="
before="$(sha "$AGY_HOOKS_CONFIG")"
out="$("$AH" install --runtime agy --root "$KIT_DIR" 2>&1)"; rc=$?
assert_true "second install exits 0" "$rc"
assert_true "second install says nothing written" "$(has "$out" 'nothing written')"
assert_true "second install leaves the file byte-equal" "$([ "$(sha "$AGY_HOOKS_CONFIG")" = "$before" ] && echo 0 || echo 1)"
assert_true "second install makes no new backup" "$([ "$(nbak agy.json)" = 1 ] && echo 0 || echo 1)"

echo "== two writing installs in one second keep both backups =="
jq 'del(.devkit)' "$AGY_HOOKS_CONFIG" > "$T/b.json"; orig="$(sha "$T/b.json")"
"$AH" install --runtime agy --config "$T/b.json" --root "$KIT_DIR" >/dev/null 2>&1
jq '.devkit.Stop = []' "$T/b.json" > "$T/b.tmp" && mv "$T/b.tmp" "$T/b.json"
"$AH" install --runtime agy --config "$T/b.json" --root "$KIT_DIR" >/dev/null 2>&1
assert_true "two backups kept" "$([ "$(nbak b.json)" = 2 ] && echo 0 || echo 1)"
hit=1; for f in "$T"/b.json.bak.*; do [ "$(sha "$f")" = "$orig" ] && hit=0; done
assert_true "the first backup still holds the original" "$hit"

echo "== check agy: 8 of 8 wired, no dead path, exit 0 =="
out="$("$AH" check --runtime agy 2>&1)"; rc=$?
assert_true "check exits 0 on a full config" "$rc"
assert_true "check row shows 8/8" "$(grep -qE '^agy +8/8 ' <<<"$out" && echo 0 || echo 1)"
assert_true "check row names the source key" "$(has "$out" '[devkit]')"
assert_true "check row shows no dead path" "$(grep -qE ' none$' <<<"$out" && echo 0 || echo 1)"

echo "== check NC: a dropped guard and a dead path both fail =="
jq '.devkit.PreToolUse |= map(select(.hooks[0].command | test("money-gate") | not))' "$AGY_HOOKS_CONFIG" > "$T/agy-short.json"
out="$(AGY_HOOKS_CONFIG="$T/agy-short.json" "$AH" check --runtime agy 2>&1)"; rc=$?
assert_true "a dropped guard exits 1" "$([ "$rc" = 1 ] && echo 0 || echo 1)"
assert_true "a dropped guard is named" "$(has "$out" '7/8 missing PreToolUse:money-gate.sh')"
sed "s#$KIT_DIR/hooks/safety-gate.sh#/nonexistent/hooks/safety-gate.sh#" "$AGY_HOOKS_CONFIG" > "$T/agy-dead.json"
out="$(AGY_HOOKS_CONFIG="$T/agy-dead.json" "$AH" check --runtime agy 2>&1)"; rc=$?
assert_true "a dead path exits 1" "$([ "$rc" = 1 ] && echo 0 || echo 1)"
assert_true "the dead path is named" "$(has "$out" '/nonexistent/hooks/safety-gate.sh')"

echo "== install devin: replaces stale kit groups in place, keeps the rest =="
stale="$(jq -c --arg r "/old/kit" 'walk(if type == "string" then gsub("\\$DEVKIT_ROOT"; $r) else . end) | .hooks' "$KIT_DIR/hooks/devin-hooks.json")"
jq -n --argjson k "$stale" '{
  agent: {name: "x"},
  hooks: {
    SessionStart: [{matcher: "", hooks: [{type: "command", command: "orca-devin-hook.sh start"}]}],
    PreToolUse: ([{matcher: "", hooks: [{type: "command", command: "devin-hooks.sh PreToolUse"}]}] + $k.PreToolUse
                 + [{hooks: [{type: "command", command: "orca-devin-hook.sh pre"}]}]),
    Stop: ($k.Stop + [{hooks: [{type: "command", command: "orca-devin-hook.sh stop"}]}])
  },
  theme_mode: "dark"}' > "$DEVIN_CONFIG"
out="$("$AH" check --runtime devin 2>&1)"; rc=$?
assert_true "check flags the stale root as dead before install" "$([ "$rc" = 1 ] && grep -qF '/old/kit/hooks/' <<<"$out" && echo 0 || echo 1)"
out="$("$AH" install --runtime devin --root "$KIT_DIR" 2>&1)"; rc=$?
assert_true "devin install exits 0" "$rc"
assert_true "devin install writes a backup" "$([ "$(nbak devin.json)" = 1 ] && echo 0 || echo 1)"
assert_true "top-level keys and their order kept" "$(jq -e 'keys_unsorted == ["agent","hooks","theme_mode"]' "$DEVIN_CONFIG" >/dev/null && echo 0 || echo 1)"
assert_true "event order kept" "$(jq -e '.hooks | keys_unsorted == ["SessionStart","PreToolUse","Stop"]' "$DEVIN_CONFIG" >/dev/null && echo 0 || echo 1)"
assert_true "non-kit groups kept, kit groups in the old slot" "$(jq -e '[.hooks.PreToolUse[] | .hooks[0].command | if test("anchor-root") then "kit" else . end] | . == ["devin-hooks.sh PreToolUse","kit","kit","kit","orca-devin-hook.sh pre"]' "$DEVIN_CONFIG" >/dev/null && echo 0 || echo 1)"
assert_true "no stale root left" "$(! grep -q '/old/kit/' "$DEVIN_CONFIG" && echo 0 || echo 1)"
out="$("$AH" check --runtime devin 2>&1)"; rc=$?
assert_true "check passes after install" "$([ "$rc" = 0 ] && grep -qE '^devin +8/8 ' <<<"$out" && echo 0 || echo 1)"
before="$(sha "$DEVIN_CONFIG")"
out="$("$AH" install --runtime devin --root "$KIT_DIR" 2>&1)"
assert_true "second devin install is a no-op" "$([ "$(sha "$DEVIN_CONFIG")" = "$before" ] && grep -qF 'nothing written' <<<"$out" && echo 0 || echo 1)"

echo "== install refuses what it cannot merge safely =="
printf '{ not json' > "$T/broken.json"; before="$(sha "$T/broken.json")"
"$AH" install --runtime agy --config "$T/broken.json" --root "$KIT_DIR" >/dev/null 2>&1; rc=$?
assert_true "invalid JSON: nonzero exit, file untouched" "$([ "$rc" != 0 ] && [ "$(sha "$T/broken.json")" = "$before" ] && echo 0 || echo 1)"
ln -s "$AGY_HOOKS_CONFIG" "$T/link.json"
"$AH" install --runtime agy --config "$T/link.json" --root "$KIT_DIR" >/dev/null 2>&1; rc=$?
assert_true "symlinked config: refused" "$([ "$rc" != 0 ] && [ -L "$T/link.json" ] && echo 0 || echo 1)"
"$AH" install --runtime agy --config "$T/x.json" --root "$T" >/dev/null 2>&1; rc=$?
assert_true "a root with no manifest: refused" "$([ "$rc" != 0 ] && [ ! -e "$T/x.json" ] && echo 0 || echo 1)"
"$AH" install --runtime agy --config "$T/dry.json" --root "$KIT_DIR" --dry-run >/dev/null 2>&1; rc=$?
assert_true "dry run writes nothing" "$([ "$rc" = 0 ] && [ ! -e "$T/dry.json" ] && echo 0 || echo 1)"

echo "== codex and claude rows =="
R="$CODEX_HOME/plugins/cache/devkit/kit/9.9.9"; mkdir -p "$R"
ln -s "$KIT_DIR/hooks" "$R/hooks"
printf '{"revision":"0123456789abcdef"}\n' > "$R/.codex-marketplace-install.json"
jq -r '.hooks | to_entries[] | .key as $e | .value | to_entries[] | .key as $g | .value.hooks | to_entries[]
  | "[hooks.state.\"kit@devkit:hooks/codex-hooks.json:\($e):\($g):\(.key)\"]\ntrusted_hash = \"sha256:x\""' \
  "$KIT_DIR/hooks/codex-hooks.json" > "$CODEX_HOME/config.toml"
out="$("$AH" check --runtime codex 2>&1)"; rc=$?
assert_true "codex: 8/8 wired and 8 trusted" "$([ "$rc" = 0 ] && grep -qF '8/8, 8 trusted' <<<"$out" && echo 0 || echo 1)"
sed -i.orig '$d' "$CODEX_HOME/config.toml"
out="$("$AH" check --runtime codex 2>&1)"; rc=$?
assert_true "codex NC: one untrusted hook fails" "$([ "$rc" = 1 ] && grep -qF '7 trusted' <<<"$out" && echo 0 || echo 1)"
out="$("$AH" check --runtime claude 2>&1)"; rc=$?
assert_true "claude: no settings file reads absent and fails" "$([ "$rc" = 1 ] && grep -qE '^claude +absent' <<<"$out" && echo 0 || echo 1)"
"$AH" check --runtime nope >/dev/null 2>&1; rc=$?
assert_true "unknown runtime exits 64" "$([ "$rc" = 64 ] && echo 0 || echo 1)"
"$AH" check --runtime >/dev/null 2>&1; rc=$?
assert_true "--runtime with no value exits 64" "$([ "$rc" = 64 ] && echo 0 || echo 1)"

echo "== claude: check fails closed on every config it cannot vouch for =="
mkdir -p "$CLAUDE_CONFIG_DIR/plugins"
printf '{}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
out="$("$AH" check --runtime claude 2>&1)"; rc=$?
assert_true "empty settings.json: 0/8 and exit 1" "$([ "$rc" = 1 ] && grep -qE '^claude +0/8 missing ' <<<"$out" && echo 0 || echo 1)"
assert_true "empty settings.json: no jq error" "$(! grep -q 'jq: error' <<<"$out" && echo 0 || echo 1)"
ln -s "$KIT_DIR" "$HOME/.claude/devkit"
cp "$KIT_DIR/settings.json" "$CLAUDE_CONFIG_DIR/settings.json"
out="$("$AH" check --runtime claude 2>&1)"; rc=$?
assert_true "installer settings.json (\$HOME paths): 8/8, no dead path, exit 0" "$([ "$rc" = 0 ] && grep -qE '^claude +8/8 .* none$' <<<"$out" && echo 0 || echo 1)"
rm "$HOME/.claude/devkit"
out="$("$AH" check --runtime claude 2>&1)"; rc=$?
assert_true "installer settings.json with the kit gone: dead paths, exit 1" "$([ "$rc" = 1 ] && grep -qF '/.claude/devkit/hooks/secrets-guard.sh' <<<"$out" && echo 0 || echo 1)"
P="$T/plugin"; mkdir -p "$P/hooks"; cp "$KIT_DIR/hooks/hooks.json" "$P/hooks/"; printf '9.9.9\n' > "$P/VERSION"
jq -n --arg p "$P" '{plugins: {"kit@test": [{installPath: $p}]}}' > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
printf '{"enabledPlugins": {"kit@test": true}}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
out="$("$AH" check --runtime claude 2>&1)"; rc=$?
assert_true "plugin with no hook scripts: dead paths named, exit 1" "$([ "$rc" = 1 ] && grep -qF "$P/hooks/secrets-guard.sh" <<<"$out" && echo 0 || echo 1)"
for f in "$KIT_DIR"/hooks/*.sh; do ln -s "$f" "$P/hooks/"; done
out="$("$AH" check --runtime claude 2>&1)"; rc=$?
assert_true "plugin with its scripts: 8/8, exit 0" "$([ "$rc" = 0 ] && grep -qE '^claude +8/8 .* none$' <<<"$out" && echo 0 || echo 1)"
printf '{ not json' > "$CLAUDE_CONFIG_DIR/settings.json"
out="$("$AH" check 2>&1)"; rc=$?
assert_true "invalid settings.json: claude row says unreadable, exit 1" "$([ "$rc" = 1 ] && grep -qE '^claude +unreadable' <<<"$out" && echo 0 || echo 1)"
assert_true "invalid settings.json: the other rows still print" "$(grep -qE '^agy +8/8' <<<"$out" && echo 0 || echo 1)"

echo "== install codex: every flag it cannot honor is refused; no live call =="
STUB="$T/approve-stub.sh"; LOG="$T/approve.log"
printf '#!/bin/bash\necho "$*" >> %q\n' "$LOG" > "$STUB"
export AGENT_HOOKS_CODEX_APPROVE="$STUB"
for args in "--dry-run" "--config $T/c.json" "--root $KIT_DIR" "--bogus" "v1 v2"; do
  # shellcheck disable=SC2086 # split the case into its words on purpose
  "$AH" install --runtime codex $args >/dev/null 2>&1; rc=$?
  assert_true "codex $args: exit 64" "$([ "$rc" = 64 ] && echo 0 || echo 1)"
done
out="$("$AH" install --runtime codex --help 2>&1)"; rc=$?
assert_true "codex --help: usage, exit 0" "$([ "$rc" = 0 ] && grep -qF 'agent-hooks install' <<<"$out" && echo 0 || echo 1)"
assert_true "none of those reached approve.sh" "$([ ! -e "$LOG" ] && echo 0 || echo 1)"
"$AH" install --runtime codex v9.9.9 >/dev/null 2>&1; rc=$?
assert_true "codex <ref>: runs approve.sh update <ref>" "$([ "$rc" = 0 ] && [ "$(cat "$LOG")" = "update v9.9.9" ] && echo 0 || echo 1)"
unset AGENT_HOOKS_CODEX_APPROVE

echo "== install prints only the part it owns, never other keys =="
printf '{"api_token": "FAKE_ADJACENT_VALUE_12345", "theme_mode": "dark"}\n' > "$T/devin-secret.json"
out="$("$AH" install --runtime devin --config "$T/devin-secret.json" --root "$KIT_DIR" 2>&1)"; rc=$?
assert_true "devin fresh install: diff shows the hook entries" "$([ "$rc" = 0 ] && grep -qF 'anchor-root.sh' <<<"$out" && echo 0 || echo 1)"
assert_true "devin fresh install: no other key in the output" "$(! grep -qE 'FAKE_ADJACENT|api_token|theme_mode' <<<"$out" && echo 0 || echo 1)"
printf '{"token": "FAKE_ADJACENT_VALUE_12345", "orca-status": {}}\n' > "$T/agy-secret.json"
out="$("$AH" install --runtime agy --config "$T/agy-secret.json" --root "$KIT_DIR" --dry-run 2>&1)"
assert_true "agy dry run: no other key in the output" "$(grep -qF 'anchor-root.sh' <<<"$out" && ! grep -qE 'FAKE_ADJACENT|orca-status' <<<"$out" && echo 0 || echo 1)"

echo
echo "test-agent-hooks: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
