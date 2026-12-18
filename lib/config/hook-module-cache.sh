#!/bin/bash
# hook-module-cache.sh -- cache of the "is this hook's module off?" answer (sourced, never run).
#
# hooks/anchor-root.sh asks the question before every non-spine hook, and the answer costs a
# bash fork plus an awk pass (about 12 ms) even when nothing changed. This file keeps the answer
# in one small file per (hook, invocation dir) and checks it with shell builtins only: no fork.
#
# Cache file layout, one record per line:
#   line 1   signature: the hook-module.sh path, the invocation dir and every env var the lookup reads
#   line 2   the answer: off | on
#   line 3+  "E<path>" a config file that existed, or "M<path>" one that did not, when written
# A hit needs: same signature, every E file older than the cache file, every M file still missing.
# The cache file's mtime is stamped before the config files are read (hook-module.sh), so an edit
# made while it computed leaves the file newer than the cache and the next call recomputes. A tie
# in mtime also counts as stale. The key is the invocation dir, so a hit needs no `git rev-parse`;
# a project root that moves under an unchanged dir (a new `git init` in a subdir) is not seen
# until a config file changes. Every doubt is a miss, and a miss runs the full lookup.
#
# HOOK_MODULE_CACHE_DIR overrides the cache dir. tests/test-anchor-module-gate.sh pins the flip.

_hm_cache_init() { # $1=hook basename  $2=path of hook-module.sh  $3=the dir the hook was invoked from
  local cwd="${3:-$PWD}" d="${HOOK_MODULE_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/devkit/hook-module}" p
  p="${cwd//[^A-Za-z0-9]/_}"
  [ "${#p}" -le 100 ] || p="${p: -100}"
  _hm_cache_dir="$d"
  _hm_cache_file="$d/${1}.${p}"
  _hm_sig="$2|$cwd|${KIT_PROJECT_ROOT:-}|${KIT_CONFIG_OPERATOR:-}|${KIT_CONFIG_ROOT:-}|${DEVKIT:-}|${DEVKIT_HOME:-}|${DWARVES_KIT:-}|${DWARVES_KIT_HOME:-}|${XDG_CONFIG_HOME:-}|${KIT_MODULES_FILE:-}|$HOME"
}

_hm_cache_hit() { # sets _hm_res; returns 0 only for a valid hit
  # shellcheck disable=SC2094 # the cache file is only read here; hook-module.sh writes a temp and renames
  local line n=0 f
  _hm_res=""
  [ -f "$_hm_cache_file" ] || return 1
  while IFS= read -r line; do
    n=$((n + 1))
    case "$n" in
      1) [ "$line" = "$_hm_sig" ] || return 1 ;;
      2) _hm_res="$line" ;;
      *) f="${line#?}"
         case "$line" in
           E*) [ -e "$f" ] && [ "$_hm_cache_file" -nt "$f" ] || return 1 ;;
           M*) [ ! -e "$f" ] || return 1 ;;
           *) return 1 ;;
         esac ;;
    esac
  done < "$_hm_cache_file"
  [ "$n" -ge 3 ] || return 1
  case "$_hm_res" in on|off) return 0 ;; *) return 1 ;; esac
}

_hm_cache_stamp() { # call BEFORE reading the config files; the stamp becomes the cache file's mtime
  _hm_stamp="$(mktemp "${TMPDIR:-/tmp}/hm-stamp.XXXXXX" 2>/dev/null)" || _hm_stamp=""
}

_hm_cache_write() { # $1=on|off  $2...=every file path the lookup read or probed
  local res="$1" f tmp; shift
  [ -n "${_hm_stamp:-}" ] || return 0
  mkdir -p "$_hm_cache_dir" 2>/dev/null || { rm -f "$_hm_stamp"; return 0; }
  tmp="$_hm_cache_file.$$"
  {
    printf '%s\n%s\n' "$_hm_sig" "$res"
    for f in "$@"; do if [ -e "$f" ]; then printf 'E%s\n' "$f"; else printf 'M%s\n' "$f"; fi; done
  } > "$tmp" 2>/dev/null && touch -r "$_hm_stamp" "$tmp" 2>/dev/null && mv -f "$tmp" "$_hm_cache_file" 2>/dev/null
  rm -f "$_hm_stamp" "$tmp" 2>/dev/null
  return 0
}
