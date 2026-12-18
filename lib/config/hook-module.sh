#!/bin/bash
# hook-module.sh -- is the module that owns this hook switched off?
#
#   hook-module.sh off <hook-script-basename> [invocation-dir]   exit 0 when the hook's module resolves to false,
#                                               exit 1 otherwise (on, spine, or unknown hook)
#
# hooks/anchor-root.sh calls it before every non-spine hook, so a plugin install (whose
# hooks/hooks.json registers every hook) still honors the module choice. The hook's module comes
# from lib/config/modules.tsv. The setting is [modules].<module> with the same precedence as
# kit_config_get: project .kit.toml, then the operator kit.toml, then the kit-root kit.toml, then
# the table's default column (core on, opt-in off). The paths honor the same overrides
# (KIT_PROJECT_ROOT, KIT_CONFIG_OPERATOR, KIT_CONFIG_ROOT, DWARVES_KIT).
#
# One awk pass over the table and the config files, no python, no sourcing: it runs on every tool
# call. Every uncertainty answers "not off" so the hook runs: a missing table, a hook the table
# does not list, the spine, a value that is not literally true or false.
# tests/test-anchor-module-gate.sh pins the precedence against kit_config_get.
#
# Trust decision: the project layer wins, as it does for kit_config_get, so a project .kit.toml
# can turn a module off for the sessions that open that repo. That is a local convenience choice,
# never the safety rules: the spine (safety-gate, secrets-guard, ship-gate and the rest) is not
# toggleable, and a [gate] key is read at the default branch by ship-gate itself. Two small
# differences from kit_config_get fail safe: an empty config file is skipped (an empty file would
# shift the layer index), and a value that is not literally true or false falls through to the
# next layer instead of ending the lookup.
[ "${1:-}" = off ] && [ -n "${2:-}" ] || exit 1
# The answer is cached per (hook, project dir) and revalidated on config-file mtimes, see
# hook-module-cache.sh. anchor-root.sh reads the cache before it forks this script; this script
# writes it. The stamp goes first so an edit during the lookup leaves the cache stale.
_hmc="${0%/*}/hook-module-cache.sh"
# shellcheck source=hook-module-cache.sh disable=SC1090,SC2154
if [ -f "$_hmc" ]; then . "$_hmc"; _hm_cache_init "$2" "$0" "${3:-$PWD}"; _hm_cache_stamp; trap 'rm -f "${_hm_stamp:-}"' EXIT; fi   # the stamp goes on every exit, a missing modules file included
_tsv="${KIT_MODULES_FILE:-${0%/*}/modules.tsv}"
[ -f "$_tsv" ] || exit 1
_files=("$_tsv"); _layers="t"
# The kit-root file: the same pick as kit_config_defaults_file in kit-config.sh.
_r="$HOME/.claude/devkit"; [ -d "$_r/lib" ] || [ ! -d "$HOME/.claude/dwarves-kit" ] || _r="$HOME/.claude/dwarves-kit"   # the old root until install.sh re-runs
_r="${KIT_CONFIG_ROOT:-${DEVKIT:-${DEVKIT_HOME:-${DWARVES_KIT:-${DWARVES_KIT_HOME:-$_r}}}}}"
# The operator file: KIT_CONFIG_OPERATOR, else ~/.config/devkit, else the old ~/.config/dwarves-kit.
_ob="${XDG_CONFIG_HOME:-$HOME/.config}"; _o="$_ob/devkit"
[ -f "$_o/kit.toml" ] || [ ! -f "$_ob/dwarves-kit/kit.toml" ] || _o="$_ob/dwarves-kit"
# Both candidates go in the cache key, present or not, so creating devkit/kit.toml later is seen.
_probe=("$HOME/.claude/devkit/lib" "$HOME/.claude/dwarves-kit" "$_r/defaults/kit.toml" "$_r/kit.toml" "$_ob/devkit/kit.toml" "$_ob/dwarves-kit/kit.toml")
_o="${KIT_CONFIG_OPERATOR:-$_o}"
if [ -f "$_r/defaults/kit.toml" ]; then _r="$_r/defaults"
elif [ -L "$_r/kit.toml" ] && [ -f "$_r/lib/../defaults/kit.toml" ]; then _r="$_r/lib/../defaults"; fi
for _l in "k:${KIT_PROJECT_ROOT:-$PWD}/kit.toml" \
          "p:${KIT_PROJECT_ROOT:-$PWD}/.kit.toml" \
          "o:$_o/kit.toml" \
          "r:$_r/kit.toml"; do
  [ -s "${_l#*:}" ] && { _files+=("${_l#*:}"); _layers="$_layers ${_l%%:*}"; }
done
_res="$(awk -F'\t' -v hook="$2" -v layers="$_layers" '
  BEGIN { split(layers, L, " ") }
  FNR == 1 { n++; insec = 0 }
  L[n] == "t" {
    if ($0 ~ /^#/ || NF < 4 || mod != "") next
    c = split($3, t, " ")
    for (i = 1; i <= c; i++) { k = t[i]; sub(/^[A-Za-z]*:/, "", k); if (k == hook) { mod = $1; def = $2 } }
    next
  }
  mod == "" { next }
  { line = $0; sub(/#.*/, "", line); gsub(/[ \t\r]/, "", line) }
  line ~ /^\[/ { insec = (L[n] == "k" ? (line == "[dev.modules]") : (line == "[modules]")); next }
  insec && index(line, mod "=") == 1 && !(L[n] in val) {
    v = substr(line, length(mod) + 2); gsub(/"/, "", v)
    if (v == "true" || v == "false") val[L[n]] = v
  }
  END {
    if (mod == "" || mod == "spine") exit
    r = ("k" in val) ? val["k"] : ("p" in val) ? val["p"] : ("o" in val) ? val["o"] : ("r" in val) ? val["r"] : (def == "core" ? "true" : "false")
    if (r == "false") print "off"
  }' "${_files[@]}" 2>/dev/null)"
[ "$_res" = off ] || _res=on
declare -F _hm_cache_write >/dev/null && _hm_cache_write "$_res" "${_files[@]}" "${_probe[@]}" "${KIT_PROJECT_ROOT:-$PWD}/kit.toml" "${KIT_PROJECT_ROOT:-$PWD}/.kit.toml" "$_o/kit.toml" "$_r/kit.toml"
[ "$_res" = off ]
