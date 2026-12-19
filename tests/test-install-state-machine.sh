#!/usr/bin/env bash
# test-install-state-machine.sh -- install.sh writes settings.json atomically, writes nothing into the
# caller's directory, takes back on --uninstall only what it added, and refuses with a non-zero exit.
# Every run gets its own HOME: the CLI shims and ~/.agents/skills follow HOME, not CLAUDE_DIR.
set -uo pipefail
KIT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/kit-install-sm.XXXXXX")" || exit 1
WORK="$(cd "$WORK" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT
PASS=0; FAIL=0
chk() { if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "ok - $1"; else FAIL=$((FAIL + 1)); echo "NOT ok - $1"; fi; }
yes_if() { local n="$1"; shift; "$@" >/dev/null 2>&1; chk "$n" $?; }
no_if() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then chk "$n" 1; else chk "$n" 0; fi; }
is_rc() { chk "$1 (exit $2, want $3)" "$([ "$2" -eq "$3" ]; echo $?)"; }

REAL_SETTINGS="$HOME/.claude/settings.json"
sum_of() { cksum < "$1" 2>/dev/null || echo absent; }
REAL_BEFORE="$(sum_of "$REAL_SETTINGS")"

# mk <name> -> a fresh home; run <home> <install args...> -> runs from $home/cwd, output in $home/out
mk() { mkdir -p "$WORK/$1/cwd" "$WORK/$1/tmp" "$WORK/$1/.claude"; printf '%s' "$WORK/$1"; }
KIT_UNDER_TEST="$KIT_DIR/install.sh"
run() {
  local h="$1"; shift
  ( cd "$h/cwd" && env -u CLAUDE_DIR -u DWARVES_KIT -u KIT_CONFIG_ROOT -u KIT_FORCE_FULL -u XDG_STATE_HOME -u XDG_CONFIG_HOME \
      -u KIT_LEDGER_DIR HOME="$h" TMPDIR="$h/tmp" KIT_CONFIG_OPERATOR="$h/none" bash "$KIT_UNDER_TEST" "$@" ) > "$h/out" 2>&1
}
said() { grep -qF -- "$2" "$1/out"; }
plugin() { mkdir -p "$1/.claude/plugins/cache/dwarves-marketplace/kit/1.0.0/lib"; }

AGENT="$(basename "$(find "$KIT_DIR/agents" -name '*.md' | sort | sed -n 1p)")"
AGENT2="$(basename "$(find "$KIT_DIR/agents" -name '*.md' | sort | sed -n 2p)")"

echo "== install, then uninstall: what the kit added goes, what the user wrote stays =="
A="$(mk a)"; S="$A/.claude/settings.json"
mkdir -p "$A/.claude/agents" "$A/.claude/commands" "$A/.local/bin" "$A/mine"
echo "my own agent" > "$A/.claude/agents/custom.md"
echo "my own reviewer, kit name" > "$A/.claude/agents/$AGENT"
echo "my command" > "$A/mine/cmd.md"
ln -s "$A/mine/cmd.md" "$A/.claude/commands/ship.md"
ln -s "$A/mine/cmd.md" "$A/.claude/commands/mine.md"
echo "my review command" > "$A/.claude/commands/review.md"
printf '#!/bin/sh\necho mine\n' > "$A/.local/bin/mytool"
printf '#!/usr/bin/env bash\n# dwarves-kit CLI shim (another install)\nexec "/elsewhere/dwarves-kit/bin/x" "$@"\n' > "$A/.local/bin/other-install"
cat > "$S" <<'JSON'
{"model": "x", "permissions": {"allow": ["Bash(ls)"], "deny": ["Read(.env)", "Read(my-secret)"]},
 "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "my-hook.sh"}]}]}}
JSON
chmod 640 "$S"; cp "$S" "$A/settings.orig"
run "$A" --with cosmetic,session,stats; is_rc "install exits 0" $? 0
no_if "the caller's directory gets no .claude/rules" test -e "$A/cwd/.claude"
yes_if "the caller's directory stays empty" test -z "$(ls -A "$A/cwd")"
yes_if "no temp file is left in TMPDIR" test -z "$(ls -A "$A/tmp")"
yes_if "no temp file is left beside settings.json" test -z "$(find "$A/.claude" -maxdepth 2 \( -name '.settings.json.*' -o -name 'INSTALL-MANIFEST.*' \))"
yes_if "settings.json keeps its mode" test "$(stat -c '%a' "$S" 2>/dev/null || stat -f '%Lp' "$S")" = 640
yes_if "positive control: a kit deny rule is merged" jq -e '.permissions.deny | index("Read(~/.ssh/**)")' "$S"
yes_if "positive control: CLI shims exist" grep -rlF "exec \"$A/.claude/devkit/bin/" "$A/.local/bin"
yes_if "positive control: a kit agent is copied" test -f "$A/.claude/agents/$AGENT2"
yes_if "install leaves the user's agent under a kit name" grep -qx "my own reviewer, kit name" "$A/.claude/agents/$AGENT"
yes_if "install leaves a user's command file under a kit name" grep -qx "my review command" "$A/.claude/commands/review.md"
run "$A" --with cosmetic; is_rc "a second install exits 0 (the deny record must survive it)" $? 0
run "$A" --uninstall; is_rc "uninstall exits 0" $? 0
no_if "the kit's CLI shims are gone" grep -rlF "exec \"$A/.claude/dwarves-kit/bin/" "$A/.local/bin"
yes_if "a user's own ~/.local/bin script survives" test -f "$A/.local/bin/mytool"
yes_if "a shim of another install survives" test -f "$A/.local/bin/other-install"
yes_if "settings.json is the user's original again" test "$(jq -S . "$S")" = "$(jq -S . "$A/settings.orig")"
yes_if "custom.md survives" grep -qx "my own agent" "$A/.claude/agents/custom.md"
yes_if "the user's agent under a kit name survives" grep -qx "my own reviewer, kit name" "$A/.claude/agents/$AGENT"
no_if "the kit's agent copy is gone" test -e "$A/.claude/agents/$AGENT2"
yes_if "a foreign symlink under a kit command name survives" test "$(readlink "$A/.claude/commands/ship.md")" = "$A/mine/cmd.md"
yes_if "a foreign symlink under its own name survives" test -L "$A/.claude/commands/mine.md"
yes_if "a user's command file survives" grep -qx "my review command" "$A/.claude/commands/review.md"
no_if "the kit's command links are gone" test -L "$A/.claude/commands/spec.md"
no_if "the manifest is gone" test -e "$A/.claude/dwarves-kit/INSTALL-MANIFEST"

echo "== a statusLine an older kit wrote is dropped on re-install; the user's own stays =="
L="$(mk oldsl)"
printf '%s\n' '{"statusLine":{"command":"bash $HOME/.claude/devkit/hooks/statusline.sh"}}' > "$L/.claude/settings.json"
run "$L" --no-mods
no_if "the old kit statusLine is gone" jq -e '.statusLine' "$L/.claude/settings.json"
M="$(mk mysl)"
printf '%s\n' '{"statusLine":{"command":"my-statusline.sh"}}' > "$M/.claude/settings.json"
run "$M" --no-mods
yes_if "a user's own statusLine survives" jq -e '.statusLine.command == "my-statusline.sh"' "$M/.claude/settings.json"

echo "== an agent copy edited after install stays; an older kit version is still the kit's =="
B="$(mk b)"; run "$B" --no-mods
echo "my edit" >> "$B/.claude/agents/$AGENT"
printf 'an older kit version\n' > "$B/.claude/agents/$AGENT2"
BM="$B/.claude/dwarves-kit/INSTALL-MANIFEST"
sed "s/^agent=$AGENT2 .*/agent=$AGENT2 $(git hash-object --no-filters "$B/.claude/agents/$AGENT2")/" "$BM" > "$BM.new" && mv "$BM.new" "$BM"
run "$B" --no-mods
yes_if "a re-install keeps the edit" grep -qx "my edit" "$B/.claude/agents/$AGENT"
yes_if "a re-install upgrades the recorded older copy" cmp -s "$B/.claude/agents/$AGENT2" "$KIT_DIR/agents/$AGENT2"
run "$B" --uninstall
yes_if "uninstall keeps the edited copy" grep -qx "my edit" "$B/.claude/agents/$AGENT"
no_if "uninstall removes the unedited copy" test -e "$B/.claude/agents/$AGENT2"

echo "== deny rules with no record stay (an install older than the manifest) =="
C="$(mk c)"; run "$C" --no-mods; rm "$C/.claude/dwarves-kit/INSTALL-MANIFEST"; run "$C" --uninstall
yes_if "an unrecorded deny rule stays" jq -e '.permissions.deny | index("Read(.env)")' "$C/.claude/settings.json"
yes_if "...and uninstall names it" said "$C" "no record that the kit added them"

echo "== plugin-compat install, then uninstall =="
D="$(mk d)"; plugin "$D"; run "$D"; is_rc "compat install exits 0" $? 0
yes_if "kit.toml links to the shipped defaults" test "$(readlink "$D/.claude/dwarves-kit/kit.toml")" = "$KIT_DIR/defaults/kit.toml"
yes_if "positive control: the VERSION link exists" test -L "$D/.claude/dwarves-kit/VERSION"
run "$D" --uninstall; is_rc "compat uninstall exits 0" $? 0
no_if "the VERSION link is gone" test -L "$D/.claude/dwarves-kit/VERSION"
no_if "the kit.toml link is gone" test -L "$D/.claude/dwarves-kit/kit.toml"
no_if "the compat CLI shims are gone" grep -rlE "(devkit|dwarves-kit) CLI shim" "$D/.local/bin"

echo "== the install dir is the checkout: its own kit.toml is never replaced =="
E="$(mk e)"; plugin "$E"; mkdir "$E/kit"
(cd "$KIT_DIR" && tar -cf - --exclude='.venv' --exclude='__pycache__' --exclude='lib/*/tests' \
  install.sh settings.json kit.toml defaults lib bin hooks commands agents docs/WORKFLOW.md docs/impl-playbook \
  WORKFLOW.md AGENTS.md VERSION .claude-plugin) | tar -xf - -C "$E/kit"
ln -s "$E/kit" "$E/.claude/dwarves-kit"
KIT_UNDER_TEST="$E/kit/install.sh"
run "$E"; is_rc "compat install over a linked checkout exits 0" $? 0
yes_if "compat: the checkout's kit.toml is untouched" cmp -s "$KIT_DIR/kit.toml" "$E/kit/kit.toml"
no_if "compat: it is still a file" test -L "$E/kit/kit.toml"
run "$E" --force-both --no-mods; is_rc "in-place full install exits 0" $? 0
yes_if "in place: the checkout's kit.toml is untouched" cmp -s "$KIT_DIR/kit.toml" "$E/kit/kit.toml"
yes_if "in place: the defaults are untouched" cmp -s "$KIT_DIR/defaults/kit.toml" "$E/kit/defaults/kit.toml"
run "$E" --uninstall
no_if "in place: uninstall takes back the recorded deny rules" jq -e '.permissions.deny' "$E/.claude/settings.json"
yes_if "in place: the checkout survives uninstall" test -f "$E/kit/kit.toml" -a -f "$E/kit/VERSION" -a -f "$E/kit/defaults/kit.toml"
KIT_UNDER_TEST="$KIT_DIR/install.sh"

echo "== a compat link made before defaults/ existed still resolves the defaults =="
L="$WORK/stale"; mkdir -p "$L"; ln -s "$KIT_DIR/lib" "$L/lib"; ln -s "$KIT_DIR/kit.toml" "$L/kit.toml"
got="$(env -u KIT_CONFIG_ROOT DWARVES_KIT="$L" KIT_PROJECT_ROOT="$WORK" KIT_CONFIG_OPERATOR="$WORK/none" \
  bash -c 'source "$1/lib/config/kit-config.sh"; kit_config_get lanes.default unset' _ "$L")"
yes_if "stale link: lanes.default resolves (got '$got')" test "$got" = normal
yes_if "stale link: the gate ledger still knows its lanes" env DWARVES_KIT="$L" KIT_PROJECT_ROOT="$WORK" KIT_CONFIG_OPERATOR="$WORK/none" \
  KIT_LEDGER_DIR="$WORK/led" bash "$L/lib/gate/gate-ledger.sh" required full

echo "== a settings.json the kit cannot read is refused, never truncated =="
i=0
for bad in '{"hooks": {' '[]' '{} {}' '{"permissions": {"deny": "x"}}'; do
  i=$((i + 1)); F="$(mk "f$i")"; printf '%s' "$bad" > "$F/.claude/settings.json"; cp "$F/.claude/settings.json" "$F/orig"
  run "$F"; is_rc "install over $bad" $? 1
  yes_if "...the file is byte for byte the same" cmp -s "$F/orig" "$F/.claude/settings.json"
  yes_if "...no temp file is left" test -z "$(ls -A "$F/tmp"; find "$F/.claude" -maxdepth 1 -name '.settings.json.*')"
done
F="$WORK/f1"
no_if "the refusal comes before any install write" test -e "$F/.claude/dwarves-kit"
yes_if "a backup copy is kept" cmp -s "$F/orig" "$(find "$F/.claude/backups" -name 'settings-invalid-*' | sed -n 1p)"
run "$F" --uninstall; is_rc "uninstall over an invalid file" $? 1
yes_if "...and leaves it alone" cmp -s "$F/orig" "$F/.claude/settings.json"
G="$(mk g)"; : > "$G/.claude/settings.json"; run "$G" --no-mods; is_rc "an empty settings.json is filled" $? 0
yes_if "...with the kit's hooks" jq -e '.hooks.PreToolUse | length > 0' "$G/.claude/settings.json"

echo "== a symlinked settings.json keeps its link =="
H="$(mk h)"; mkdir "$H/dots"; echo '{"model":"x"}' > "$H/dots/s.json"; ln -s ../dots/s.json "$H/.claude/settings.json"
run "$H" --no-mods; is_rc "install exits 0" $? 0
yes_if "the link stays" test "$(readlink "$H/.claude/settings.json")" = ../dots/s.json
yes_if "the target got the merge" jq -e '.model == "x" and (.hooks.PreToolUse | length > 0)' "$H/dots/s.json"

echo "== a refusal is non-zero and writes nothing =="
P="$(mk p)"; plugin "$P"; run "$P" --with stats; is_rc "plugin present, --with stats" $? 64
no_if "...and no install dir appears" test -e "$P/.claude/dwarves-kit"
no_if "...and no shim appears" test -e "$P/.local"
run "$P" --with stats --force-both --no-mods; is_rc "plugin present, --with stats --force-both" $? 0
run "$P" --uninstall --bogus-flag; is_rc "--uninstall --bogus-flag" $? 64
yes_if "...and nothing was uninstalled" test -f "$P/.claude/dwarves-kit/INSTALL-STAMP"
run "$P" --uninstall --with stats; is_rc "--uninstall --with stats" $? 64

yes_if "the real settings.json is untouched" test "$REAL_BEFORE" = "$(sum_of "$REAL_SETTINGS")"
echo "---"; echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
