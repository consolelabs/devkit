#!/usr/bin/env bash
# gate-policy.sh -- is a quality gate switched on for this project?
#
# The one reader of the `[gate]` block (kit-root kit.toml, then the operator overlay,
# then the project's .kit.toml, which wins). Hooks call THIS script instead of reading
# config themselves, so the standing lint "no hook reads kit.toml at runtime" stays
# true and there is one place the default lives.
#
# Quality gates are OPT-IN: a gate is on only when its key resolves to a literal `true`.
# The kit root says false for every key but three: board_row_gate, fixture_identities and review_verdict
# default ON (DEFAULT_ON), because a check nobody switched on would cover nothing. For the rest, an
# operator turns them on machine-wide in ~/.config/devkit/kit.toml, a repo turns one on with `<key> = true` in its .kit.toml
# (never commit-gated: turning a gate on is not a bypass). A project-level `false` over an
# operator `true` counts only once .kit.toml is committed and clean: the hooks read the
# working tree, so an uncommitted file would let the gated agent switch its own gate off
# with no trace in the PR. An unknown key, a missing resolver, or a reader error means ON,
# so a broken kit never silently drops a gate an operator turned on.
# A config file that writes the key in a TOML form the line reader cannot read (`[dev]` +
# `gate.<key> = true`, a quoted header, an inline table) also means ON, with a stderr line naming
# the file: read as unset, an odd `true` would be ignored without a word.
#
# Exit-code contract for callers: 0 = on, 1 = off by config. Callers treat EVERY other exit
# (a broken or unreadable copy of this script, 2/126/127) as on.
#
# Safety gates (safety-gate.sh, secrets-guard.sh) have no key here on purpose. They stop
# destructive git and credential leaks, not quality drift, and cannot be switched off.
#
# `--at <base>` reads the project layer from `git show <base>:.kit.toml` (absent at the base
# means no project layer) instead of the working tree. A base copy is committed by definition,
# so its `false` applies without the clean check. The ship-gate floor uses it so a PR cannot
# switch off its own floor. Operator and kit-root layers are unchanged.
#
# Usage:
#   gate-policy.sh enabled <key> [project-root] [--at <base>]   exit 0 = on, exit 1 = off by config (only 1)
#   gate-policy.sh resolve <project-root> <key>[@<base>]...   several switches in one call: one line
#                                                  "<key>@<base><TAB>on|off" each, in the order asked
#   gate-policy.sh keys                            the known keys, one per line
#
# <key>: proof_of_done | lane_gates | understanding_gate | commit_format | board_row_gate | fixture_identities | review_verdict
set -uo pipefail
GATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KEYS="proof_of_done lane_gates understanding_gate commit_format board_row_gate fixture_identities review_verdict"
DEFAULT_ON="board_row_gate fixture_identities review_verdict"   # the code default when no config file names the key

# _at_load <root> <base>: the project files committed at <base>, as $_AT_K (kit.toml) and $_AT_L (.kit.toml).
# `resolve` asks for several keys at one base, so they are read from git once per base.
_AT_REV=""; _AT_K=""; _AT_L=""
_at_drop() { [ -z "$_AT_K$_AT_L" ] || rm -f "$_AT_K" "$_AT_L"; _AT_REV=""; _AT_K=""; _AT_L=""; }
trap _at_drop EXIT
_at_load() {
  [ "$_AT_REV" != "$2" ] || return 0
  _at_drop
  _AT_K="$(mktemp "${TMPDIR:-/tmp}/kit-gate-at.XXXXXX")" && _AT_L="$(mktemp "${TMPDIR:-/tmp}/kit-gate-at.XXXXXX")" || return 1
  kit_config_show_kit_at "$1" "$2" >| "$_AT_K" || : >| "$_AT_K"
  kit_config_show_legacy_at "$1" "$2" >| "$_AT_L" || : >| "$_AT_L"
  _AT_REV="$2"
}

enabled() {
  local key="${1:-}" root="${2:-$PWD}" at=""
  if [ "${3:-}" = "--at" ]; then at="${4:-}"; fi
  case " $KEYS " in *" $key "*) ;; *) return 0 ;; esac
  # shellcheck source=lib/config/kit-config.sh
  source "$GATE_DIR/../config/kit-config.sh" 2>/dev/null || return 0
  # The line reader runs under the same locale as the shape check below.
  export LC_ALL=C
  # A layer that writes the key in a form the line reader cannot read (`[dev]` +
  # `gate.<key> = true`, a quoted header, an inline table) would read as unset and be skipped
  # without a word. Such a file turns the gate ON, loudly: an odd `true` gets what it meant, and
  # an odd `false` cannot switch a gate off.
  local pair sec f ln
  local -a layers
  if [ -n "$at" ]; then
    _at_load "$root" "$at" || return 0
    layers=("dev.gate:$_AT_K" "gate:$_AT_L")
  else
    layers=("dev.gate:$root/kit.toml" "gate:$root/.kit.toml")
  fi
  layers+=("gate:$(kit_config_operator)" "gate:$(kit_config_root)")
  for pair in "${layers[@]}"; do
    sec="${pair%%:*}"; f="${pair#*:}"
    [ -s "$f" ] || continue
    ln="$(_kit_toml_shape "$f" "$sec" "$key" bool key where)" && continue
    case "$f" in "$_AT_K") f="$at:kit.toml" ;; "$_AT_L") f="$at:.kit.toml" ;; esac
    echo "gate-policy: $f line ${ln:-?} cannot be read the way TOML reads it, and it may set [$sec] $key; treating the gate as on (write a plain [$sec] table with $key = true or false)" >&2
    return 0
  done
  # What the operator overlay and the kit root say, with the project file out of the picture.
  local def=false; case " $DEFAULT_ON " in *" $key "*) def=true ;; esac
  local rest; rest="$(KIT_PROJECT_ROOT=/nonexistent kit_config_get "gate.$key" "$def" 2>/dev/null)" || return 0
  local pv="" pfile="" hit=""
  if [ -n "$at" ]; then
    pv="$(_kit_toml_get "$_AT_K" dev.gate "$key")"
    [ -n "$pv" ] || pv="$(_kit_toml_get "$_AT_L" gate "$key")"
  else
    hit="$(_kit_project_get_with_file "$root" gate "$key")"
    if [ -n "$hit" ]; then
      pfile="${hit%%$'\t'*}"
      pv="${hit#*$'\t'}"
    fi
  fi
  case "$pv" in
    true) return 0 ;;
    false)
      # At a base, the file is committed by definition: no clean check.
      [ -n "$at" ] && return 1
      # A project-level off over an operator on: only when the winning file is tracked and unmodified.
      if [ -n "$pfile" ] && kit_config_tracked_clean "$pfile"; then
        return 1
      fi
      [ "$rest" = "true" ] && echo "gate-policy: [gate] $key = false in ${pfile:-$root/kit.toml} is not applied until the file is committed and clean" >&2
      ;;
  esac
  [ "$rest" = "true" ]
}

resolve() {
  local root="${1:-$PWD}" q on; shift
  for q in "$@"; do
    case "$q" in *@*) ;; *) q="$q@" ;; esac
    on=on; enabled "${q%%@*}" "$root" --at "${q#*@}"; [ "$?" -ne 1 ] || on=off
    printf '%s\t%s\n' "$q" "$on"
  done
}

case "${1:-}" in
  enabled) shift; enabled "$@" ;;
  resolve) shift; resolve "$@" ;;
  keys)    printf '%s\n' $KEYS ;;
  *) sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2; exit 64 ;;
esac
