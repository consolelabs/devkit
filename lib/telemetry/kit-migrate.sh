#!/usr/bin/env bash
# kit-migrate.sh -- the ONE install-time migration of legacy kit logs into the durable ledger root.
#
# WHY: a hook must never run migration code. The ledger resolver and the hook-log resolver used to
# copy old logs (cp -Rn, cp -n) on first use, and hooks reach both. The copy now lives here and
# runs once, from install.sh and lib/adopt.sh. Every runtime path only resolves a directory.
#
# Three additive, no-clobber moves, each guarded by a sentinel and none deleting a source:
#   0. the pre-rename XDG corpus: <state>/dwarves-kit/logs/.  ->  <state>/devkit/logs/  (.state-migrated)
#   1. the run corpus: ~/.claude/dwarves-kit/logs/.  ->  <ledger root>/
#   2. the hook logs (the files in _KIT_HOOK_LOG_NAMES) -> <ledger root>/hooks/
# Until move 0 lands, the resolver keeps reading <state>/dwarves-kit/logs, so a hook log written into
# <state>/devkit/logs can never hide the old run ledgers. Move 0 runs first, then 1 and 2 target devkit.
#
# Contract:
#   kit_migrate            -> run both moves; always returns 0 (a hiccup must never break an install)
#   bash kit-migrate.sh    -> the same, as a command
#
# Guards: a pinned root ($KIT_LEDGER_DIR, $DWARVES_KIT_LOG_DIR) never ingests the machine corpus or
# the old default dir (a test's temp dir must not); it still adopts hook logs that sat directly in
# it. A fixture $CLAUDE_DIR and [ledger].location = "isolated" skip everything.
[ -n "${_KIT_MIGRATE_SOURCED:-}" ] && return 0 2>/dev/null || true
_KIT_MIGRATE_SOURCED=1

_KIT_MIGRATE_SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/telemetry/kit-log-dir.sh
source "$_KIT_MIGRATE_SELF/kit-log-dir.sh" || { echo "kit-migrate: lib/telemetry/kit-log-dir.sh missing or unreadable" >&2; return 1 2>/dev/null || exit 1; }

# The files a hook appends to. Only these move; nothing else in the old dir is touched.
_KIT_HOOK_LOG_NAMES="anti-rationalization board-row-gate citation-guard commit-format safety-gate secrets-guard ship-gate slop-cleaner spec-drift-guard"

# A knob pins the root: the caller owns that path.
_kit_root_pinned() { [ "${KIT_LEDGER_DIR+set}" = "set" ] || [ -n "${DEVKIT_LOG_DIR:-}" ] || [ -n "${DWARVES_KIT_LOG_DIR:-}" ]; }

# _kit_state_refuse <dst> <reason>: say why the state move did not land. The reason also goes to
# <dst>/.state-migrate-refused, but never when devkit or devkit/logs is a symlink (that write would
# land wherever the link points). No sentinel is written, so the resolver keeps the old dir.
_kit_state_refuse() {
  echo "kit-migrate: state move refused, $2" >&2
  [ -d "$1" ] && [ ! -L "$1" ] && [ ! -L "${1%/*}" ] && printf '%s\n' "$2" > "$1/.state-migrate-refused" 2>/dev/null
  return 0
}

# _kit_tree_has_no_links <dir>: true when find walks the whole tree without error and finds no
# symlink. The status is read off the command substitution, never a pipe or process substitution.
_kit_tree_has_no_links() {
  local out
  out="$(find "$1" -type l -print 2>/dev/null)" || return 1
  [ -z "$out" ]
}

# _kit_migrate_state: copy the pre-rename XDG corpus into <state>/devkit/logs, then drop the
# .state-migrated sentinel that flips the resolver. cp -n never overwrites a file already in devkit
# and the old dir is never touched. Nothing is copied, and no sentinel lands, when:
#   - dwarves-kit, dwarves-kit/logs, devkit or devkit/logs is a symlink, or any symlink sits inside
#     either tree (a copy would write, or read, through it);
#   - find cannot read the whole old tree (an unreadable subdir would hide uncopied runs).
# The sentinel lands only when every regular file of the old dir is present in devkit afterwards
# (checked, not read off cp's exit code, which differs between BSD and uutils for a skipped file),
# so a refused or partial move retries on the next run.
_kit_migrate_state() {
  local b="${XDG_STATE_HOME:-$HOME/.local/state}" src dst f files d
  src="$b/dwarves-kit/logs"; dst="$b/devkit/logs"
  [ -f "$dst/.state-migrated" ] && return 0
  [ -d "$src" ] || return 0
  for d in "$b/dwarves-kit" "$src" "$b/devkit" "$dst"; do
    if [ -L "$d" ]; then _kit_state_refuse "$dst" "symlink: $d"; return 0; fi
  done
  _kit_tree_has_no_links "$src" || { _kit_state_refuse "$dst" "old dir unreadable or holds a symlink: $src"; return 0; }
  mkdir -p "$dst" 2>/dev/null || return 0
  _kit_tree_has_no_links "$dst" || { _kit_state_refuse "$dst" "new dir unreadable or holds a symlink: $dst"; return 0; }
  cp -Rn "$src/." "$dst/" 2>/dev/null || true
  files="$(find "$src" -type f -print 2>/dev/null)" || { _kit_state_refuse "$dst" "old dir not fully readable: $src"; return 0; }
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    [ -e "$dst/${f#"$src"/}" ] || { _kit_state_refuse "$dst" "not copied: $f"; return 0; }
  done <<< "$files"
  : > "$dst/.state-migrated" 2>/dev/null || return 0
  rm -f "$dst/.state-migrate-refused" 2>/dev/null
  return 0
}

# _kit_migrate_corpus <durable>: copy the legacy run corpus in. The sentinel lands only on cp
# success, so a partial copy (permissions, disk) retries on the next install. A symlinked legacy dir
# is refused: no copy, no .migrated, a .migrate-refused reason instead, and the next run retries.
_kit_migrate_corpus() {
  local durable="$1" legacy
  legacy="$(kit_legacy_log_dir)"
  [ "$durable" = "$legacy" ] && return 0
  [ -f "$durable/.migrated" ] && return 0
  mkdir -p "$durable" 2>/dev/null || return 0
  if [ -d "$legacy" ] && [ ! -L "$legacy" ]; then
    # -R recursive, -n no-clobber; the trailing /. copies contents, not the dir itself.
    if cp -Rn "$legacy/." "$durable/" 2>/dev/null; then
      : > "$durable/.migrated" 2>/dev/null || true
      rm -f "$durable/.migrate-refused" 2>/dev/null || true
    fi
  elif [ -L "$legacy" ]; then
    # Never migrate THROUGH a symlink: cp would dereference it and fan an attacker-planted
    # target's contents into the corpus /kit:retro and the eval read. Warn and record the reason,
    # but never write .migrated: the sentinel means "the corpus is present here", and nothing was copied.
    echo "kit-migrate: legacy log dir is a symlink; refusing to migrate through it ($legacy)" >&2
    printf 'legacy-symlink: %s\n' "$legacy" > "$durable/.migrate-refused" 2>/dev/null || true
  else
    # Fresh install: no legacy dir ever existed. Mark done.
    : > "$durable/.migrated" 2>/dev/null || true
  fi
  return 0
}

# _kit_migrate_hook_logs <root>: copy old hook logs into <root>/hooks. Sources, in order: the root
# itself (hook logs sat directly in it when a knob pinned it) and the old default dir. cp -n never
# overwrites, old files are never deleted, a symlinked source is refused. The sentinel lands only
# when every copy succeeded, so a partial copy retries.
_kit_migrate_hook_logs() {
  local root="$1" dir="$1/hooks" src name ok=1 srcs=("$1")
  [ -f "$dir/.migrated" ] && return 0
  mkdir -p "$dir" 2>/dev/null || return 0
  _kit_root_pinned || srcs+=("$(kit_legacy_log_dir)")
  for src in "${srcs[@]}"; do
    [ -d "$src" ] && [ ! -L "$src" ] || continue
    for name in $_KIT_HOOK_LOG_NAMES; do
      [ -f "$src/$name.log" ] && [ ! -L "$src/$name.log" ] || continue
      cp -n "$src/$name.log" "$dir/$name.log" 2>/dev/null || [ -e "$dir/$name.log" ] || ok=0
    done
  done
  [ "$ok" = 1 ] && : > "$dir/.migrated" 2>/dev/null
  return 0
}

kit_migrate() {
  [ -z "${CLAUDE_DIR:-}" ] || [ "$CLAUDE_DIR" = "$HOME/.claude" ] || return 0
  local root; root="$(kit_resolve_log_dir 2>/dev/null)" || return 0
  [ -n "$root" ] || return 0
  # The resolver picked the pre-rename XDG dir: move it into devkit first, then resolve again.
  if [ "$root" = "${XDG_STATE_HOME:-$HOME/.local/state}/dwarves-kit/logs" ] && ! _kit_root_pinned; then
    _kit_migrate_state
    root="$(kit_resolve_log_dir 2>/dev/null)" || return 0
    # Still on the old dir: the move was refused or is partial. Touch nothing until it lands;
    # the corpus and hook-log moves below would write .migrated into the old dir, or through a link.
    [ "$root" = "${XDG_STATE_HOME:-$HOME/.local/state}/dwarves-kit/logs" ] && return 0
  fi
  [ "$root" = "$PWD/.kit/logs" ] && return 0
  _kit_root_pinned || _kit_migrate_corpus "$root"
  _kit_migrate_hook_logs "$root"
  return 0
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  kit_migrate
fi
