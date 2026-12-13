#!/usr/bin/env bash
# test-devkit-runtime-defaults.sh -- runtime state, cache, log and env defaults prefer devkit, and a
# host that ran before the rename keeps its data and its old env names with zero loss.
#
# Precedence pinned here:
#   env:   DEVKIT_* > DWARVES_KIT_* > default
#   paths: explicit env > devkit dir (run-log root: once .state-migrated is set) > old dwarves-kit dir holding data > devkit default
# Sections: 1 fresh host, 2 old state and cache, 3 run-log root, 4 env names, 5 install.sh shims.
# Every case runs under `env -i` with a temp HOME, so a real host's dirs and vars never leak in.
# Run: bash tests/test-devkit-runtime-defaults.sh [section ...]   (no args = every section; the
# negative controls in docs/verification/devkit-runtime-defaults.md run one section at a time)
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DP="$KIT_DIR/lib/config/data-path.sh"
KLD="$KIT_DIR/lib/telemetry/kit-log-dir.sh"
KCFG="$KIT_DIR/lib/config/kit-config.sh"
LDATA="$KIT_DIR/lib/gate/lane-data.sh"
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "  FAIL $1: want '$3' got '$2'"; fi; }
T="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)" || exit 1   # physical path: macOS /var is a link to /private/var
trap 'case "$T" in /*/*) command rm -rf -- "$T" ;; esac 2>/dev/null' EXIT
new_home() { local h; h="$(mktemp -d "$T/h.XXXXXX")" || return 1; printf '%s' "$h"; }

# dp <home> <verb> <kind> <name> [VAR=val ...]: the data-path resolver, scrubbed environment.
dp() {
  local h="$1" verb="$2" kind="$3" name="$4"; shift 4
  env -i PATH="$PATH" HOME="$h" KIT_CONFIG_OPERATOR="$h/none" KIT_CONFIG_ROOT="$h/none" "$@" bash "$DP" "$verb" "$kind" "$name"
}
# logdir <home> [VAR=val ...]: the run-log root kit_resolve_log_dir picks.
logdir() {
  local h="$1"; shift
  env -i PATH="$PATH" HOME="$h" KIT_CONFIG_OPERATOR="$h/none" KIT_CONFIG_ROOT="$h/none" KIT_PROJECT_ROOT="$h/none" "$@" \
    bash -c '. "$1"; kit_resolve_log_dir' _ "$KLD" 2>/dev/null
}

sec1() {
echo "== 1 fresh host: devkit names =="
H="$(new_home)"
check "state harvest -> .local/state/devkit" "$(dp "$H" path state harvest)" "$H/.local/state/devkit/harvest"
check "cache context-hints -> .cache/devkit" "$(dp "$H" path cache context-hints)" "$H/.cache/devkit/context-hints"
check "fresh source is default" "$(dp "$H" source state harvest)" default
check "XDG_STATE_HOME is honored" "$(dp "$H" path state intel XDG_STATE_HOME="$H/xs")" "$H/xs/devkit/intel"
check "XDG_CACHE_HOME is honored" "$(dp "$H" path cache update-notice XDG_CACHE_HOME="$H/xc")" "$H/xc/devkit/update-notice"
leak=""
while read -r kind name; do
  [ "$kind" = config ] && continue
  p="$(dp "$H" path "$kind" "$name")"
  case "$p" in */dwarves-kit/*) leak="$leak $kind/$name" ;; esac
done < <(bash "$DP" entries)
check "no state or cache entry defaults to dwarves-kit" "$leak" ""
check "resolving creates nothing" "$([ -e "$H/.local/state" ] && echo yes || echo no)" no
check "fresh log root -> devkit/logs" "$(logdir "$H")" "$H/.local/state/devkit/logs"

}

sec2() {
echo "== 2 existing host: old state and cache keep working =="
H="$(new_home)"; mkdir -p "$H/.local/state/dwarves-kit/harvest/sweep" "$H/.cache/dwarves-kit/context-hints"
echo cursor > "$H/.local/state/dwarves-kit/harvest/sweep/cursor.json"; echo timer > "$H/.cache/dwarves-kit/context-hints/s1.json"
check "old XDG state is used" "$(dp "$H" path state harvest)" "$H/.local/state/dwarves-kit/harvest"
check "...and reports legacy" "$(dp "$H" source state harvest)" legacy
check "old XDG cache is used" "$(dp "$H" path cache context-hints)" "$H/.cache/dwarves-kit/context-hints"
check "the cursor is intact through the resolved path" "$(cat "$(dp "$H" path state harvest)/sweep/cursor.json")" cursor
check "the cache file is intact through the resolved path" "$(cat "$(dp "$H" path cache context-hints)/s1.json")" timer
check "an entry the old dir lacks still gets the devkit default" "$(dp "$H" path state intel)" "$H/.local/state/devkit/intel"
check "old XDG_STATE_HOME dir is used too" "$(dp "$H" path state harvest XDG_STATE_HOME="$H/xs")" "$H/xs/devkit/harvest"
mkdir -p "$H/xs/dwarves-kit/harvest"; echo c2 > "$H/xs/dwarves-kit/harvest/c"
check "...under a custom XDG_STATE_HOME" "$(dp "$H" path state harvest XDG_STATE_HOME="$H/xs")" "$H/xs/dwarves-kit/harvest"
mkdir -p "$H/.local/state/devkit/harvest"
check "an empty devkit dir does not hide the old data" "$(dp "$H" path state harvest)" "$H/.local/state/dwarves-kit/harvest"
echo new > "$H/.local/state/devkit/harvest/c"
check "once the devkit dir holds data it wins" "$(dp "$H" path state harvest)" "$H/.local/state/devkit/harvest"
check "...and reports default" "$(dp "$H" source state harvest)" default
check "an explicit entry env var still beats both" "$(dp "$H" path state harvest HARVEST_STATE_DIR="$H/pin")" "$H/pin"
# The older ~/.claude/dwarves-kit/state path still resolves while nothing else holds data.
H="$(new_home)"; mkdir -p "$H/.claude/dwarves-kit/state/intake-sweep"; echo k > "$H/.claude/dwarves-kit/state/intake-sweep/keys"
check "the ~/.claude legacy path still resolves" "$(dp "$H" path state intake-sweep)" "$H/.claude/dwarves-kit/state/intake-sweep"
# One ledger, one dir: the old XDG dir wins over the ~/.claude one, as the old default did.
mkdir -p "$H/.local/state/dwarves-kit/intake-sweep"; echo k2 > "$H/.local/state/dwarves-kit/intake-sweep/keys"
check "old XDG data wins over the ~/.claude legacy path" "$(dp "$H" path state intake-sweep)" "$H/.local/state/dwarves-kit/intake-sweep"

}

sec3() {
echo "== 3 run-log root =="
H="$(new_home)"
mkdir -p "$H/.local/state/dwarves-kit/logs/runs"; echo run > "$H/.local/state/dwarves-kit/logs/runs/r1.log"
check "old logs dir with data is kept" "$(logdir "$H")" "$H/.local/state/dwarves-kit/logs"
check "the old corpus is readable at the resolved root" "$(cat "$(logdir "$H")/runs/r1.log")" run
mkdir -p "$H/.local/state/devkit/logs"
check "an empty devkit logs dir does not hide the corpus" "$(logdir "$H")" "$H/.local/state/dwarves-kit/logs"
echo new > "$H/.local/state/devkit/logs/x"
check "a hook log in devkit logs does not hide the old corpus" "$(logdir "$H")" "$H/.local/state/dwarves-kit/logs"
: > "$H/.local/state/devkit/logs/.state-migrated"
check "devkit logs dir wins once kit-migrate marked the move" "$(logdir "$H")" "$H/.local/state/devkit/logs"
H="$(new_home)"
check "DWARVES_KIT_LOG_DIR still pins the root" "$(logdir "$H" DWARVES_KIT_LOG_DIR="$H/old")" "$H/old"
check "DEVKIT_LOG_DIR pins the root" "$(logdir "$H" DEVKIT_LOG_DIR="$H/new")" "$H/new"
check "DEVKIT_LOG_DIR beats DWARVES_KIT_LOG_DIR" "$(logdir "$H" DEVKIT_LOG_DIR="$H/new" DWARVES_KIT_LOG_DIR="$H/old")" "$H/new"
check "KIT_LEDGER_DIR beats both" "$(logdir "$H" KIT_LEDGER_DIR="$H/led" DEVKIT_LOG_DIR="$H/new" DWARVES_KIT_LOG_DIR="$H/old")" "$H/led"
PYD="$(PYTHONDONTWRITEBYTECODE=1 env -i PATH="$PATH" HOME="$H" python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import events; print(events.default_log_dir())' "$KIT_DIR/lib/bench")"
check "bench default_log_dir: fresh -> devkit/logs" "$PYD" "$H/.local/state/devkit/logs"
mkdir -p "$H/.local/state/dwarves-kit/logs"; echo x > "$H/.local/state/dwarves-kit/logs/x"
PYD="$(PYTHONDONTWRITEBYTECODE=1 env -i PATH="$PATH" HOME="$H" python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import events; print(events.default_log_dir())' "$KIT_DIR/lib/bench")"
check "bench default_log_dir: old dir with data is kept" "$PYD" "$H/.local/state/dwarves-kit/logs"
PYD="$(PYTHONDONTWRITEBYTECODE=1 env -i PATH="$PATH" HOME="$H" DEVKIT_LOG_DIR="$H/n" DWARVES_KIT_LOG_DIR="$H/o" python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import events; print(events.default_log_dir())' "$KIT_DIR/lib/bench")"
check "bench default_log_dir: DEVKIT_LOG_DIR beats the legacy var" "$PYD" "$H/n"

}

sec4() {
echo "== 4 env names =="
H="$(new_home)"
root() { local h="$1"; shift; env -i PATH="$PATH" HOME="$h" "$@" bash -c '. "$1"; kit_config_root' _ "$KCFG" 2>/dev/null; }
check "kit root: DWARVES_KIT works alone" "$(root "$H" DWARVES_KIT=/o)" "/o/kit.toml"
check "kit root: DWARVES_KIT_HOME works alone" "$(root "$H" DWARVES_KIT_HOME=/oh)" "/oh/kit.toml"
check "kit root: DEVKIT works alone" "$(root "$H" DEVKIT=/n)" "/n/kit.toml"
check "kit root: DEVKIT_HOME works alone" "$(root "$H" DEVKIT_HOME=/nh)" "/nh/kit.toml"
check "kit root: DEVKIT beats DWARVES_KIT" "$(root "$H" DEVKIT=/n DWARVES_KIT=/o)" "/n/kit.toml"
check "kit root: DEVKIT_HOME beats DWARVES_KIT" "$(root "$H" DEVKIT_HOME=/nh DWARVES_KIT=/o)" "/nh/kit.toml"
check "kit root: KIT_CONFIG_ROOT still beats all" "$(root "$H" KIT_CONFIG_ROOT=/k DEVKIT=/n DWARVES_KIT=/o)" "/k/kit.toml"
lanes() { local h="$1"; shift; env -i PATH="$PATH" HOME="$h" "$@" bash -c '. "$1"; lane_declared_names' _ "$LDATA" 2>/dev/null; }
mkdir -p "$H/ld-old" "$H/ld-new"; : > "$H/ld-old/oldlane.plan"; : > "$H/ld-new/newlane.plan"
check "lanes dir: DWARVES_KIT_LANES_D works alone" "$(lanes "$H" DWARVES_KIT_LANES_D="$H/ld-old" | tr ' ' '\n' | grep -c '^oldlane$' || true)" 1
check "lanes dir: DEVKIT_LANES_D works alone" "$(lanes "$H" DEVKIT_LANES_D="$H/ld-new" | tr ' ' '\n' | grep -c '^newlane$' || true)" 1
both="$(lanes "$H" DEVKIT_LANES_D="$H/ld-new" DWARVES_KIT_LANES_D="$H/ld-old")"
check "lanes dir: DEVKIT_LANES_D beats the legacy var (new lane seen)" "$(printf '%s' "$both" | tr ' ' '\n' | grep -c '^newlane$' || true)" 1
check "lanes dir: ...and the legacy dir is not read" "$(printf '%s' "$both" | tr ' ' '\n' | grep -c '^oldlane$' || true)" 0
# ship-gate prints its resolved cd target when the print switch is on; the push text is built so this
# file never carries it literally.
PUSH="git ""push"
cddir() { local h="$1"; shift; printf '{"tool_input":{"command":"cd %s && %s -q origin feat/x"}}' "$h" "$PUSH" | env -i PATH="$PATH" HOME="$h" "$@" bash "$KIT_DIR/hooks/ship-gate.sh" 2>/dev/null; }
check "print switch: DWARVES_KIT_PRINT_CDDIR works alone" "$(cddir "$H" DWARVES_KIT_PRINT_CDDIR=1 | head -1)" "$H"
check "print switch: DEVKIT_PRINT_CDDIR works alone" "$(cddir "$H" DEVKIT_PRINT_CDDIR=1 | head -1)" "$H"
check "print switch: DEVKIT_PRINT_CDDIR=0 beats DWARVES_KIT_PRINT_CDDIR=1" "$(cddir "$H" DEVKIT_PRINT_CDDIR=0 DWARVES_KIT_PRINT_CDDIR=1 | head -1)" ""
# anchor-root hands both names to the guard it runs.
G="$H/guard.sh"; printf '#!/bin/bash\nprintf "%%s|%%s" "${DEVKIT_INVOCATION_CWD:-}" "${DWARVES_KIT_INVOCATION_CWD:-}"\n' > "$G"
out="$(cd "$H" && env -i PATH="$PATH" HOME="$H" bash "$KIT_DIR/hooks/anchor-root.sh" "$G" 2>/dev/null)"
check "anchor-root exports both invocation-cwd names" "$out" "$(cd "$H" && pwd)|$(cd "$H" && pwd)"

}

sec5() {
echo "== 5 install.sh compat shims stay =="
check "install.sh still names the legacy home" "$(grep -c 'KIT_LEGACY_HOME="\$CLAUDE_DIR/dwarves-kit"' "$KIT_DIR/install.sh" || true)" 1
check "install.sh still drops a root link for the old name" "$(grep -c 'kit_drop_root_link "\$CLAUDE_DIR/devkit" dwarves-kit' "$KIT_DIR/install.sh" || true)" 1
check "install.sh still recognizes old CLI shims" "$(grep -c 'devkit|dwarves-kit) CLI shim' "$KIT_DIR/install.sh" || true)" 2
rc=0; bash "$KIT_DIR/tests/test-devkit-rename-compat.sh" >/dev/null 2>&1 || rc=$?
check "the install rename-compat suite is green" "$rc" 0
}

sections=("$@"); [ "$#" -gt 0 ] || sections=(1 2 3 4 5)
for n in "${sections[@]}"; do "sec$n"; done
echo
echo "test-devkit-runtime-defaults: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
