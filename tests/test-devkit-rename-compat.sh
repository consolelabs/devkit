#!/usr/bin/env bash
# test-devkit-rename-compat.sh -- the install root moved from ~/.claude/dwarves-kit to ~/.claude/devkit
# and the operator config from ~/.config/dwarves-kit to ~/.config/devkit. Live hosts still carry the
# old names (a real ~/.claude/dwarves-kit with logs/ and state/, a LaunchAgent watching
# ~/.config/dwarves-kit/kit.toml), so the rename must not lose or hide a byte of either.
#   1. fresh install: devkit is the real root, dwarves-kit links to it, a re-run changes nothing
#   2. upgrade of a plugin-compat root (symlinks plus real logs/ and state/): data kept byte for byte
#      through both names, idempotent on a second run
#   3. upgrade of a full bash install root (copied lib/, stamp, manifest, rendered kit.toml)
#   4. new code before install.sh runs: the root and the operator kit.toml fall back to the old names,
#      and prefer the new ones once they exist
#   5. negative controls: an unknown user file, or a data file that differs between the two roots,
#      stops the install before it moves anything
#   6. --uninstall keeps logs/ and state/, and keeps the root link while they are there; a root left
#      empty loses its link
#   7. --uninstall on a host never upgraded works on the old root in place
set -euo pipefail
KIT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# Each case runs in its own throwaway HOME; the operator layer is pinned there too.
export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-rename-compat-none.$$"
T="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
chk() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

# Live examples and Hermes commands must work even without the old symlink.
for consumer in integrations/hermes/skills/kit-{board,precedent}/SKILL.md \
  examples/hello-spec/{.kit.toml,AGENTS.md,CLAUDE.md,WORKFLOW.md,docs/verification/README.md}; do
  if grep -Fq '.claude/devkit/' "$KIT_DIR/$consumer" && ! grep -Fq '.claude/dwarves-kit/' "$KIT_DIR/$consumer"; then
    ok "primary root in $consumer"
  else
    bad "primary root in $consumer"
  fi
done
if grep -Fq '.config/devkit/kit.toml' "$KIT_DIR/examples/hello-spec/.kit.toml"; then
  ok "example points to primary operator config"
else
  bad "example points to primary operator config"
fi

# run_install <home> [args] -- install.sh against a sandbox HOME, nothing inherited that points at
# the real machine (CLAUDE_DIR, XDG dirs, ledger and data roots, a pinned kit root).
run_install() {
  local h="$1"; shift
  env -u CLAUDE_DIR -u XDG_STATE_HOME -u XDG_CACHE_HOME -u XDG_CONFIG_HOME -u KIT_LEDGER_DIR \
    -u DWARVES_KIT_LOG_DIR -u KIT_DATA_ROOT -u DWARVES_KIT -u CLAUDE_PLUGIN_ROOT \
    HOME="$h" KIT_CONFIG_OPERATOR="$h/op" bash "$KIT_DIR/install.sh" "$@"
}

# seed_data <root> -- the data a live root carries; keeps a pristine copy under $T/orig to compare.
seed_data() {
  mkdir -p "$1/logs" "$1/state/cursors" "$T/orig"
  printf 'run 1\x00\x01binary tail\n' > "$1/logs/keep.log"
  printf '{"cursor": 42}\n' > "$1/state/keep.json"
  printf 'deep\n' > "$1/state/cursors/last-ledger"
  cp "$1/logs/keep.log" "$1/state/keep.json" "$T/orig/"
}

# same_data <root> <label> -- the seeded files read back byte for byte through <root>.
same_data() {
  chk "$2: logs/keep.log byte for byte" "cmp -s '$1/logs/keep.log' '$T/orig/keep.log'"
  chk "$2: state/keep.json byte for byte" "cmp -s '$1/state/keep.json' '$T/orig/keep.json'"
  chk "$2: nested state file kept" "[ \"\$(cat '$1/state/cursors/last-ledger' 2>/dev/null)\" = deep ]"
}

# no_loops <claude dir> -- neither root ever links inside itself.
no_loops() {
  chk "$2: no devkit/devkit" "[ ! -e '$1/devkit/devkit' ] && [ ! -L '$1/devkit/devkit' ]"
  chk "$2: no devkit/dwarves-kit" "[ ! -e '$1/devkit/dwarves-kit' ] && [ ! -L '$1/devkit/dwarves-kit' ]"
}

# A hook to probe, read from the module table (the update-notice hook, a core module).
HK="$(awk -F'\t' '$1 == "update_check" { split($3, a, ":"); print a[2] }' "$KIT_DIR/lib/config/modules.tsv")"
[ -n "$HK" ] || { echo "FAIL no update_check hook in modules.tsv"; exit 1; }

# legacy_root_of <home> <args> -- install fresh, then rename the root back to the old name: the
# layout an installer from before the rename leaves (the same entries under the old name).
legacy_root_of() {
  local h="$1"; shift
  mkdir -p "$h"
  run_install "$h" "$@" > "$h.seed.log" 2>&1 || bad "seed install for $h"
  rm "$h/.claude/dwarves-kit" && mv "$h/.claude/devkit" "$h/.claude/dwarves-kit"
}

# --- 1. fresh install ---------------------------------------------------------------------------
H1="$T/fresh"; mkdir -p "$H1"
if run_install "$H1" > "$T/fresh.1.log" 2>&1; then ok "fresh: install exits 0"; else bad "fresh: install exits 0"; sed -n '1,40p' "$T/fresh.1.log"; fi
C1="$H1/.claude"
chk "fresh: devkit is a real dir" "[ -d '$C1/devkit' ] && [ ! -L '$C1/devkit' ]"
chk "fresh: devkit holds the stamp, lib and hooks" "[ -f '$C1/devkit/INSTALL-STAMP' ] && [ -d '$C1/devkit/lib' ] && [ -f '$C1/devkit/hooks/$HK' ]"
chk "fresh: dwarves-kit is the compat link to devkit" "[ -L '$C1/dwarves-kit' ] && [ \"\$(readlink '$C1/dwarves-kit')\" = devkit ]"
chk "fresh: a hook path under the old name resolves" "[ -f '$C1/dwarves-kit/hooks/$HK' ] && [ '$C1/dwarves-kit/hooks/$HK' -ef '$C1/devkit/hooks/$HK' ]"
chk "fresh: settings.json hook commands use the primary root" "jq -r '.. | .command? // empty' '$C1/settings.json' | grep -q 'devkit/hooks/'"
if run_install "$H1" > "$T/fresh.2.log" 2>&1; then ok "fresh: second run exits 0"; else bad "fresh: second run exits 0"; fi
chk "fresh: second run keeps the link" "[ \"\$(readlink '$C1/dwarves-kit')\" = devkit ]"
chk "fresh: second run adds no hook twice" "[ \"\$(jq -r '.. | .command? // empty' '$C1/settings.json' | sort | uniq -d | wc -l | tr -d ' ')\" = 0 ]"
no_loops "$C1" fresh

# --- 2. upgrade of a plugin-compat root (the live host layout) -----------------------------------
H2="$T/compat"; C2="$H2/.claude"; L2="$C2/dwarves-kit"
mkdir -p "$C2/plugins/cache/dwarves-marketplace/kit/1.0.0/lib"
legacy_root_of "$H2"
chk "compat: the old root holds links into the checkout" "[ -d '$L2' ] && [ ! -L '$L2' ] && [ -L '$L2/lib' ]"
seed_data "$L2"
if run_install "$H2" > "$T/compat.1.log" 2>&1; then ok "compat: upgrade exits 0"; else bad "compat: upgrade exits 0"; sed -n '1,40p' "$T/compat.1.log"; fi
chk "compat: took the plugin compat branch" "grep -q 'COMPAT-ONLY' '$T/compat.1.log'"
chk "compat: devkit is now the real root" "[ -d '$C2/devkit' ] && [ ! -L '$C2/devkit' ]"
chk "compat: dwarves-kit is now the link" "[ -L '$L2' ] && [ \"\$(readlink '$L2')\" = devkit ]"
same_data "$C2/devkit" "compat (devkit)"
same_data "$L2" "compat (dwarves-kit)"
chk "compat: lib still resolves through the old name" "[ -f '$L2/lib/config/kit-config.sh' ]"
if run_install "$H2" > "$T/compat.2.log" 2>&1; then ok "compat: second run exits 0"; else bad "compat: second run exits 0"; fi
same_data "$L2" "compat rerun (dwarves-kit)"
no_loops "$C2" compat

# --- 3. upgrade of a full bash install root ------------------------------------------------------
# The layout an old installer leaves: a fresh install's root, renamed back to the old name.
H3="$T/full"; C3="$H3/.claude"
legacy_root_of "$H3"
# The old install registered its mod copies under the old root name.
sed 's|/\.claude/devkit/|/.claude/dwarves-kit/|g' "$C3/settings.json" > "$T/full.settings" && cat "$T/full.settings" > "$C3/settings.json"
chk "full: seed settings name the old root for mods" "jq -r '.env.CLAUDE_CODE_PLUGIN_DIRS // empty' '$C3/settings.json' | grep -q '/dwarves-kit/integrations/'"
seed_data "$C3/dwarves-kit"
if run_install "$H3" > "$T/full.1.log" 2>&1; then ok "full: upgrade exits 0"; else bad "full: upgrade exits 0"; sed -n '1,40p' "$T/full.1.log"; fi
chk "full: copied lib moved to devkit" "[ -d '$C3/devkit/lib' ] && [ ! -L '$C3/devkit/lib' ]"
chk "full: stamp rewritten in devkit" "[ -f '$C3/devkit/INSTALL-STAMP' ]"
chk "full: dwarves-kit is the link" "[ \"\$(readlink '$C3/dwarves-kit')\" = devkit ]"
same_data "$C3/dwarves-kit" "full (dwarves-kit)"
chk "full: no mod is registered under the old root name" "! jq -r '.env.CLAUDE_CODE_PLUGIN_DIRS // empty' '$C3/settings.json' | grep -q '/dwarves-kit/integrations/'"
chk "full: each mod is registered once" "[ -z \"\$(jq -r '.env.CLAUDE_CODE_PLUGIN_DIRS // empty' '$C3/settings.json' | tr ':' '\n' | sed 's|.*/||' | sort | uniq -d)\" ]"
if run_install "$H3" > "$T/full.2.log" 2>&1; then ok "full: second run exits 0"; else bad "full: second run exits 0"; fi
no_loops "$C3" full

# --- 4. new code before install.sh runs: fall back to the old names -----------------------------
H4="$T/before"; mkdir -p "$H4/.claude/dwarves-kit" "$H4/.config/dwarves-kit"
printf '[compat]\nprobe = "legacy-value"\n[modules]\nupdate_check = false\n' > "$H4/.config/dwarves-kit/kit.toml"
printf '{"from": "legacy"}\n' > "$H4/.config/dwarves-kit/board.json"
# cfg <expr> -- evaluate a resolver call with only the sandbox HOME in play.
cfg() {
  env -u KIT_CONFIG_OPERATOR -u XDG_CONFIG_HOME -u KIT_CONFIG_ROOT -u DWARVES_KIT -u DWARVES_BOARD_CONFIG \
    HOME="$H4" bash -c ". '$KIT_DIR/lib/config/kit-config.sh'; . '$KIT_DIR/lib/config/data-path.sh'; $1"
}
if [ "$(cfg 'HOME="$HOME/empty" kit_config_root')" = "$H4/empty/.claude/devkit/kit.toml" ]; then
  ok "no install: kit root defaults to devkit"
else
  bad "no install: kit root defaults to devkit"
fi
if [ "$(cfg 'DWARVES_KIT="$HOME/custom" kit_config_root')" = "$H4/custom/kit.toml" ]; then
  ok "explicit DWARVES_KIT wins over the installed roots"
else
  bad "explicit DWARVES_KIT wins over the installed roots"
fi
chk "before: kit root falls back to dwarves-kit" "[ \"\$(cfg kit_config_root)\" = '$H4/.claude/dwarves-kit/kit.toml' ]"
chk "before: operator kit.toml falls back to dwarves-kit" "[ \"\$(cfg kit_config_operator)\" = '$H4/.config/dwarves-kit/kit.toml' ]"
chk "before: an operator key reads from the old file" "[ \"\$(cfg 'kit_config_get_root compat.probe none')\" = legacy-value ]"
chk "before: board.json falls back to dwarves-kit" "[ \"\$(cfg 'kit_data_path config board.json')\" = '$H4/.config/dwarves-kit/board.json' ]"
# hm -- the hook gate's own reader (it sources nothing): exit 0 when the hook's module is off.
hm() {
  (cd "$T" && env -u KIT_CONFIG_OPERATOR -u XDG_CONFIG_HOME -u KIT_CONFIG_ROOT -u DWARVES_KIT -u KIT_PROJECT_ROOT \
    HOME="$H4" bash "$KIT_DIR/lib/config/hook-module.sh" off "$HK")
}
chk "before: the hook gate reads the module switch from the old operator file" "hm"
mkdir -p "$H4/.claude/devkit"
chk "before: an empty devkit dir does not win over the old root" "[ \"\$(cfg kit_config_root)\" = '$H4/.claude/dwarves-kit/kit.toml' ]"
mkdir -p "$H4/.claude/devkit/lib" "$H4/.config/devkit"
printf '[compat]\nprobe = "devkit-value"\n[modules]\nupdate_check = true\n' > "$H4/.config/devkit/kit.toml"
chk "mixed: board.json falls back per file after kit.toml moves" "[ \"\$(cfg 'kit_data_path config board.json')\" = '$H4/.config/dwarves-kit/board.json' ]"
printf '{"from": "devkit"}\n' > "$H4/.config/devkit/board.json"
chk "after: kit root prefers devkit" "[ \"\$(cfg kit_config_root)\" = '$H4/.claude/devkit/kit.toml' ]"
chk "after: operator kit.toml prefers devkit" "[ \"\$(cfg kit_config_operator)\" = '$H4/.config/devkit/kit.toml' ]"
chk "after: an operator key reads from the devkit file" "[ \"\$(cfg 'kit_config_get_root compat.probe none')\" = devkit-value ]"
chk "after: board.json prefers devkit" "[ \"\$(cfg 'kit_data_path config board.json')\" = '$H4/.config/devkit/board.json' ]"
chk "after: the hook gate reads the module switch from the devkit operator file" "! hm"
chk "install never writes the operator config dirs" "[ ! -e '$H1/.config/devkit' ] && [ ! -e '$H2/.config/devkit' ] && [ ! -e '$H3/.config/devkit' ]"

# --- 5. negative controls: refuse before moving anything -----------------------------------------
H5="$T/unknown"; C5="$H5/.claude"; mkdir -p "$C5/dwarves-kit"
seed_data "$C5/dwarves-kit"
printf 'my own notes\n' > "$C5/dwarves-kit/notes.txt"
ln -s "$KIT_DIR/lib" "$C5/dwarves-kit/lib"
if run_install "$H5" > "$T/unknown.log" 2>&1; then bad "unknown file: install refuses (exit non-zero)"; else ok "unknown file: install refuses (exit non-zero)"; fi
chk "unknown file: the error names it" "grep -q 'notes.txt' '$T/unknown.log'"
chk "unknown file: kept intact" "[ \"\$(cat '$C5/dwarves-kit/notes.txt')\" = 'my own notes' ]"
chk "unknown file: old root still a real dir" "[ -d '$C5/dwarves-kit' ] && [ ! -L '$C5/dwarves-kit' ]"
chk "unknown file: old root links untouched" "[ -L '$C5/dwarves-kit/lib' ]"
chk "unknown file: no devkit root made" "[ ! -e '$C5/devkit' ]"
same_data "$C5/dwarves-kit" "unknown file (old root)"

H6="$T/conflict"; C6="$H6/.claude"; mkdir -p "$C6/dwarves-kit" "$C6/devkit/logs"
seed_data "$C6/dwarves-kit"
printf 'a newer, different log\n' > "$C6/devkit/logs/keep.log"
if run_install "$H6" > "$T/conflict.log" 2>&1; then bad "data conflict: install refuses"; else ok "data conflict: install refuses"; fi
chk "data conflict: the newer devkit file is not clobbered" "[ \"\$(cat '$C6/devkit/logs/keep.log')\" = 'a newer, different log' ]"
same_data "$C6/dwarves-kit" "data conflict (old root)"
chk "data conflict: old root still a real dir" "[ -d '$C6/dwarves-kit' ] && [ ! -L '$C6/dwarves-kit' ]"

# --- 6. uninstall keeps the data and the old path to it -----------------------------------------
if run_install "$H2" --uninstall > "$T/uninstall.log" 2>&1; then ok "uninstall: exits 0"; else bad "uninstall: exits 0"; sed -n '1,30p' "$T/uninstall.log"; fi
chk "uninstall: kit links in the root removed" "[ ! -e '$C2/devkit/lib' ] && [ ! -L '$C2/devkit/lib' ]"
same_data "$C2/devkit" "uninstall (devkit)"
same_data "$C2/dwarves-kit" "uninstall (old name still reaches the data)"
# A root with nothing left behind loses its link on a later uninstall.
mv "$C2/devkit/logs" "$C2/devkit/state" "$T/"
find "$C2/devkit" -mindepth 1 -depth -type d -empty -delete
if run_install "$H2" --uninstall > "$T/uninstall.2.log" 2>&1; then ok "uninstall of an empty root: exits 0"; else bad "uninstall of an empty root: exits 0"; fi
chk "uninstall of an empty root: compat link removed" "[ ! -e '$C2/dwarves-kit' ] && [ ! -L '$C2/dwarves-kit' ]"

# --- 7. uninstall on a host never upgraded ------------------------------------------------------
H7="$T/never"; C7="$H7/.claude"
legacy_root_of "$H7"
seed_data "$C7/dwarves-kit"
if run_install "$H7" --uninstall > "$T/never.log" 2>&1; then ok "never upgraded: uninstall exits 0"; else bad "never upgraded: uninstall exits 0"; sed -n '1,30p' "$T/never.log"; fi
chk "never upgraded: no devkit root made" "[ ! -e '$C7/devkit' ] && [ ! -L '$C7/devkit' ]"
chk "never upgraded: the old root stays a real dir" "[ -d '$C7/dwarves-kit' ] && [ ! -L '$C7/dwarves-kit' ]"
chk "never upgraded: copied lib and stamp removed" "[ ! -e '$C7/dwarves-kit/lib' ] && [ ! -e '$C7/dwarves-kit/INSTALL-STAMP' ]"
same_data "$C7/dwarves-kit" "never upgraded"

[ "$fail" -eq 0 ] && echo "PASS test-devkit-rename-compat" || { echo "FAIL test-devkit-rename-compat"; exit 1; }
