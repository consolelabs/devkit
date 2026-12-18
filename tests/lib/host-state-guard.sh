#!/usr/bin/env bash
# host-state-guard.sh -- fail when a test run changes the REAL kit state on the host.
#
# WHY: lib/adopt.sh and install.sh run lib/telemetry/kit-migrate.sh, which writes under
# ${XDG_STATE_HOME:-$HOME/.local/state}/{devkit,dwarves-kit}. A suite that leaves HOME or
# XDG_STATE_HOME pointing at the real host wrote migration sentinels into a developer's live
# state. Isolating each suite is the fix; this guard is the check that an isolation did not rot.
#
# It watches two bases, because run-all.sh unsets XDG_STATE_HOME for every suite and a suite
# then falls back to $HOME/.local/state: ${XDG_STATE_HOME} (when set) and $HOME/.local/state.
# Under each, only the two kit dirs (devkit, dwarves-kit) are read. It is read-only: find + stat,
# nothing is created, touched or removed there.
#
# Usage (CLI):
#   host-state-guard.sh snapshot <out-file>             write the snapshot
#   host-state-guard.sh diff <before> <after>           print mutations; exit 1 when any
#   host-state-guard.sh run <label> -- <cmd> [args...]  snapshot, run, snapshot, report; exit 1 on a
#                                                       mutation, else the command's own status
# Usage (sourced): hsg_snapshot, hsg_diff, hsg_report, hsg_suspects.
#
# Snapshot line: <kind>\t<path>\t<size>\t<mtime>; kind f (file), d (dir), l (symlink); size and
# mtime are "-" for d and l (a dir's mtime only repeats its children's creates and removes).
# Diff line:     CREATED|REMOVED|MODIFIED\t<path>\t<mtime-after or ->.
#
# Other processes on the host write here too: every kit hook appends to <root>/hooks/*.log on each tool
# call, a concurrent real session appends to proof-overrides.log, a parallel run-all appends to
# suite-times.tsv. The snapshots cannot tell those from a suite, so a pre-existing file that only
# GREW is judged by the bytes it gained: bytes that carry a temp path (/tmp/, /var/folders/,
# /private/var/, the expanded $TMPDIR) came from a test fixture and fail; bytes that do not are a live write and
# pass. Created and removed entries, and a file that shrank or changed in place, always fail.
# With a writer trace the writer decides for two kinds of file. hsg_trace_begin exports KIT_WRITE_TRACE; the
# kit's two log writers (ledger_append in lib/ledger/ledger.sh, kit_hook_log_dir in lib/telemetry/hook-log-dir.sh)
# append the file or dir they are about to write to it, and only the suite's process tree inherits that env.
# A path in the trace (or under a traced hooks/ dir) always fails, create or append. A hook log that grew
# without being traced is a live session's, even when its line names that session's temp dir (spec-drift-guard
# logs the cwd). A new logs/runs/*.log that is not traced is a live agent's gate ledger. Every other file keeps
# the temp-path rule above, and created and removed entries anywhere else still fail. A write that bypasses both
# writers is not attributed to the suite.
# Strict (no tolerance) when CI is set or KIT_HOST_STATE_GUARD_STRICT=1. Two more knobs:
#   KIT_HOST_STATE_GUARD=off            skip the guard entirely
#   KIT_HOST_STATE_GUARD_IGNORE=<ere>   drop diff lines whose path matches this regex
# The report prints which suites were running when each changed file was written.

# hsg_trace_begin <file>: start an empty writer trace and export it to every process started after.
hsg_trace_begin() {
  [ -n "${1:-}" ] || return 2
  : >"$1" || return 2
  export KIT_WRITE_TRACE="$1"
}

_hsg_bases() {
  { [ -n "${XDG_STATE_HOME:-}" ] && printf '%s\n' "$XDG_STATE_HOME"
    [ -n "${HOME:-}" ] && printf '%s\n' "$HOME/.local/state"
    :; } | awk '!seen[$0]++'
}

# GNU stat takes -c, BSD stat takes -f; `stat -c` on a BSD stat fails, which is the probe.
_hsg_stat_files() {
  if stat -c '%Y' / >/dev/null 2>&1; then
    find "$@" -type f -exec stat -c 'f	%n	%s	%Y' {} + 2>/dev/null
  else
    find "$@" -type f -exec stat -f 'f	%N	%z	%m' {} + 2>/dev/null
  fi
}

hsg_snapshot() {
  local out="$1" base name dirs=() tmp
  [ -n "$out" ] || return 2
  # read, not word-splitting: a HOME or XDG_STATE_HOME with spaces stays one path.
  while IFS= read -r base; do
    for name in devkit dwarves-kit; do
      if [ -e "$base/$name" ] || [ -L "$base/$name" ]; then dirs+=("$base/$name"); fi
    done
  done < <(_hsg_bases)
  tmp="$out.tmp.$$"
  : >"$tmp" || return 2
  if [ "${#dirs[@]}" -gt 0 ]; then
    {
      find "${dirs[@]}" -type d 2>/dev/null | awk '{ print "d\t" $0 "\t-\t-" }'
      find "${dirs[@]}" -type l 2>/dev/null | awk '{ print "l\t" $0 "\t-\t-" }'
      _hsg_stat_files "${dirs[@]}"
    } | env LC_ALL=C sort -t "	" -k2,2 >"$tmp"
  fi
  mv "$tmp" "$out"
}

# _hsg_gained_names_temp <file> <old-size>: 0 when the bytes after <old-size> name a temp path
# (/tmp/, /var/folders/, /private/var/, or the expanded $TMPDIR), or when they cannot be read, so
# an unreadable file is never waved through. grep drains its whole input (no -q): an early exit
# would SIGPIPE tail, and under pipefail that failure would flip the verdict to "live write".
_hsg_gained_names_temp() {
  local pats=(-e /tmp/ -e /var/folders/ -e /private/var/) st
  [ -z "${TMPDIR:-}" ] || pats+=(-e "$TMPDIR")
  tail -c +$(( $2 + 1 )) "$1" 2>/dev/null | grep -aF "${pats[@]}" >/dev/null
  st=("${PIPESTATUS[@]}")
  [ "${st[0]}" -eq 0 ] || return 0
  [ "${st[1]}" -eq 0 ]
}

# _hsg_traced <trace> <path>: 0 when the suite tree wrote <path>: the trace holds the file itself, or a
# directory (a line ending in /) above it.
_hsg_traced() {
  awk -v p="$2" '$0 == p || (substr($0, length($0)) == "/" && index(p, $0) == 1) { f = 1; exit } END { exit !f }' "$1"
}

hsg_diff() {
  local before="$1" after="$2" ignore="${KIT_HOST_STATE_GUARD_IGNORE:-}" tolerate=1 trace="${3:-${KIT_WRITE_TRACE:-}}"
  local kind path mtime oldsize newsize
  if [ -n "${CI:-}" ] || [ "${KIT_HOST_STATE_GUARD_STRICT:-}" = "1" ]; then tolerate=0; fi
  awk -F'\t' '
    FILENAME == ARGV[1] { b[$2] = $1 "\t" $3 "\t" $4; next }
    { a[$2] = 1; v = $1 "\t" $3 "\t" $4
      if (!($2 in b)) print "CREATED\t" $2 "\t" $4
      else if (b[$2] != v) print "MODIFIED\t" $2 "\t" $4 }
    END { for (k in b) if (!(k in a)) print "REMOVED\t" k "\t-" }
  ' "$before" "$after" | env LC_ALL=C sort -t "	" -k2,2 | while IFS="	" read -r kind path mtime; do
    if [ -n "$ignore" ] && [[ "$path" =~ $ignore ]]; then continue; fi
    if [ "$tolerate" -eq 1 ] && [ "$kind" != REMOVED ] && ! { [ -f "$trace" ] && _hsg_traced "$trace" "$path"; }; then
      if [ "$kind" = CREATED ] && [ -f "$trace" ] && [[ "$path" == */logs/runs/*.log ]]; then
        continue # a live agent's run log: the suite tree never wrote it
      fi
      if [ "$kind" = MODIFIED ]; then
        oldsize="$(HSG_P="$path" awk -F'\t' '$2 == ENVIRON["HSG_P"] && $1 == "f" { print $3; exit }' "$before")"
        newsize="$(HSG_P="$path" awk -F'\t' '$2 == ENVIRON["HSG_P"] && $1 == "f" { print $3; exit }' "$after")"
        # Grew: a hook log the suite tree did not write is a live session's, whatever paths its line names;
        # any other file is a live write when the gained bytes name no temp path.
        if [[ "$oldsize" =~ ^[0-9]+$ ]] && [[ "$newsize" =~ ^[0-9]+$ ]] && [ "$newsize" -gt "$oldsize" ] \
           && { { [ -f "$trace" ] && [[ "$path" == */logs/hooks/*.log ]]; } || ! _hsg_gained_names_temp "$path" "$oldsize"; }; then
          continue
        fi
      fi
    fi
    printf '%s\t%s\t%s\n' "$kind" "$path" "$mtime"
  done
}

# hsg_suspects <diff-file> <windows-file>: windows lines are "<suite> <start-epoch> <end-epoch>".
# Prints the suites whose window holds a changed file's mtime (1s slack), one per line, deduped.
hsg_suspects() {
  awk -F'\t' '
    FILENAME == ARGV[1] { if ($3 ~ /^[0-9]+$/) m[++n] = $3; next }
    { split($0, w, " ")
      for (i = 1; i <= n; i++) if (m[i] >= w[2] - 1 && m[i] <= w[3] + 1) { print w[1]; break } }
  ' "$1" "$2" 2>/dev/null | awk '!s[$0]++'
}

# hsg_report <label> <diff-file> [<windows-file>]: the loud message, on stderr. Returns 1 when the
# diff holds anything, 0 when it is empty.
hsg_report() {
  local label="$1" diff="$2" windows="${3:-}" n sus=""
  n="$(wc -l <"$diff" | tr -d ' ')"
  [ "$n" -gt 0 ] || return 0
  {
    echo "HOST STATE MUTATED: $label changed the real kit state ($n entries)"
    sed 's/^/  /' "$diff"
    if [ -n "$windows" ] && [ -f "$windows" ]; then
      sus="$(hsg_suspects "$diff" "$windows" | tr '\n' ' ')"
      echo "  suspect suites (running when a changed file was written): ${sus:-none matched by mtime, any suite in this run}"
    fi
    echo "  fix: isolate HOME and XDG_STATE_HOME in the suite (see tests/test-adopt.sh); a live kit hook on this host can also"
    echo "       write here: KIT_HOST_STATE_GUARD_IGNORE=<regex> drops known paths, KIT_HOST_STATE_GUARD=off skips the guard"
  } >&2
  return 1
}

hsg_run() {
  local label="$1" tmp rc leak=0
  shift
  [ "${1:-}" = "--" ] && shift
  [ "$#" -gt 0 ] || { echo "host-state-guard: run needs a command" >&2; return 2; }
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/hsg.XXXXXX")" || return 2
  hsg_trace_begin "$tmp/trace" || return 2
  hsg_snapshot "$tmp/before" || { echo "host-state-guard: snapshot failed" >&2; return 2; }
  "$@"; rc=$?
  hsg_snapshot "$tmp/after" || { echo "host-state-guard: snapshot failed" >&2; return 2; }
  hsg_diff "$tmp/before" "$tmp/after" "$tmp/trace" >"$tmp/diff"
  hsg_report "$label" "$tmp/diff" || leak=1
  unset KIT_WRITE_TRACE
  rm -rf "$tmp"
  [ "$leak" -eq 1 ] && return 1
  return "$rc"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  case "${1:-}" in
    snapshot) hsg_snapshot "${2:?out-file}" ;;
    diff) out="$(hsg_diff "${2:?before}" "${3:?after}")"
          [ -z "$out" ] || { printf '%s\n' "$out"; exit 1; } ;;
    run) shift; label="${1:?label}"; shift; hsg_run "$label" "$@" ;;
    *) echo "usage: host-state-guard.sh snapshot <out> | diff <before> <after> | run <label> -- <cmd>..." >&2; exit 64 ;;
  esac
fi
