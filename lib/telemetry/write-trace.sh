#!/usr/bin/env bash
# write-trace.sh -- tell the host-state guard (tests/lib/host-state-guard.sh) who writes a kit log.
#
# Sourced by lib/ledger/ledger.sh and lib/telemetry/hook-log-dir.sh, only when a guard run may be active
# (KIT_WRITE_TRACE set, or a guard marker dir exists), so a normal write pays one test and no fork.
#
#   kit_write_trace <path>   path is the file or dir (a trailing /) the caller is about to write
#
# Two cases, decided by the writer's own process tree:
#   - KIT_WRITE_TRACE is set: the writer descends from a guarded suite run. Append the path to that file.
#   - It is not, and a live guard run is registered (marker file <pid> in the marker dir, holding the path
#     of its live trace): if the writer is NOT a descendant of that guard pid, it is another process on the
#     host (a live agent, a hook of another session). Append the path to the guard's live trace.
#     A descendant without the env (env -i, a stripped child) is logged nowhere, so the guard sees an
#     unattributed write and fails closed.
# Never fails the caller. Bash 3.2 safe.

# _kit_wt_descends <ancestor-pid>: 0 when this process runs under <ancestor-pid>. One ps, one awk.
_kit_wt_descends() {
  ps -axo pid=,ppid= 2>/dev/null | awk -v me="$$" -v g="$1" '
    { pp[$1] = $2 }
    END { for (p = me + 0; p > 1; p = pp[p] + 0) if (p == g + 0) exit 0; exit 1 }'
}

kit_write_trace() {
  local p="$1" dir m pid live
  if [ -n "${KIT_WRITE_TRACE:-}" ]; then
    printf '%s\n' "$p" 2>/dev/null >> "$KIT_WRITE_TRACE" || true
    return 0
  fi
  dir="${KIT_HSG_MARK_DIR:-/tmp/.devkit-host-guard.$UID}"
  for m in "$dir"/*; do
    [ -f "$m" ] || continue
    pid="${m##*/}"
    kill -0 "$pid" 2>/dev/null || continue
    IFS= read -r live < "$m" || continue
    [ -n "$live" ] || continue
    _kit_wt_descends "$pid" && continue
    printf '%s\n' "$p" 2>/dev/null >> "$live" || true
  done
  return 0
}
