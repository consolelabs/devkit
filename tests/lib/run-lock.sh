#!/usr/bin/env bash
# run-lock.sh -- admission control for heavy kit test runs: one at a time per host, and only on a quiet host.
#
# Several sessions on one machine ran the full suites at once beside CI VMs: load hit 1000 and swap filled.
# A rule in a worker spec stopped nobody. This is the same rule in code.
#
# Usage:
#   in-process (run-all.sh, bin/test-affected), once the run knows it will start more than one suite:
#     source "$KIT_DIR/tests/lib/run-lock.sh"
#     run_lock_acquire || exit $?        # 75 when it gave up waiting
#     trap '...; run_lock_release' EXIT  # in the runner's own EXIT trap
#   whole script (tests/test-wrap.sh), at the top, before any work:
#     source "$KIT_DIR/tests/lib/run-lock.sh"; run_lock_exec "$KIT_DIR/tests/<this>.sh" "$@"
#     The script is re-run as a child under the lock; the parent exits with the child's status.
#
# Order: take the lock, then wait while the host is busy, holding the lock, so only one waiter polls the load.
# Busy means the 1-minute load is KIT_SUITE_MAX_LOAD (default 30) or more, or, on macOS, free swap is under
# KIT_SUITE_MIN_SWAP_GB (default 4) once the swap file has grown to that size (a small swap file is always
# "under 4 GB free" and says nothing about pressure). One budget, KIT_TEST_LOCK_WAIT seconds (default 1800),
# covers the lock wait and the busy wait together. When it runs out: one line saying what it waited for, exit 75.
#
# Env: KIT_SUITE_LOCK=off|<path>  off skips the lock and the gate; a path moves the lock (default
#                                 $HOME/.local/state/mini-suite.lock). CI skips both unless this is set.
#                                 The old KIT_TEST_LOCK=0 is gone: it was copied into every worker command and bypassed the rule.
#      KIT_TEST_LOCK_HELD         set by the holder; nested runners skip locking
#      KIT_TEST_LOCK_WAIT=<s>     give up after this long, exit 75 (default 1800)
#      KIT_TEST_LOCK_POLL=<s>     lock poll interval (default 2)
#      KIT_SUITE_GATE_POLL=<s>    load and swap poll interval (default 30)
#      KIT_SUITE_MAX_LOAD, KIT_SUITE_MIN_SWAP_GB   the gate thresholds
#      Test seams: KIT_LOAD_STUB / KIT_LOAD_STUB_FILE (lib/host/load-warn.sh), KIT_SUITE_SWAPUSAGE (a vm.swapusage line)
# The lock is a directory made with mkdir (atomic, and macOS has no flock). It holds `info`: the holder pid,
# its command, its start time. A lock whose pid is dead is reclaimed with one log line.
# bash 3.2 compatible.

_RL_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_RL_DIR=""

_rl_info() { sed -n "$1p" "$_RL_DIR/info" 2>/dev/null; } # 1=pid 2=command 3=start time

# Release only what this shell took: the info pid must be ours.
run_lock_release() {
  [ -n "$_RL_DIR" ] && [ "$(_rl_info 1)" = "$$" ] && rm -rf "$_RL_DIR"
  return 0
}

_rl_skip() { # 0 when this run takes no lock and passes no gate
  [ "${KIT_SUITE_LOCK:-}" = "off" ] && return 0
  [ -n "${CI:-}" ] && [ -z "${KIT_SUITE_LOCK:-}" ] && return 0
  [ -n "${KIT_TEST_LOCK_HELD:-}" ] && return 0
  return 1
}

# _rl_busy: returns 0 and sets _RL_WHY when the host is too loaded to start a heavy run.
_rl_busy() {
  local max="${KIT_SUITE_MAX_LOAD:-30}" minswap="${KIT_SUITE_MIN_SWAP_GB:-4}" load sw
  case "$max" in ''|*[!0-9.]*) max=30 ;; esac
  case "$minswap" in ''|*[!0-9.]*) minswap=4 ;; esac
  load="$(bash "$_RL_LIB/../../lib/host/load-warn.sh" --load 2>/dev/null)"
  case "$load" in
    ''|*[!0-9.]*) ;;
    *) if awk -v l="$load" -v m="$max" 'BEGIN { exit !(l + 0 >= m + 0) }'; then
         _RL_WHY="1-min load $load is $max or more"; return 0
       fi ;;
  esac
  sw="${KIT_SUITE_SWAPUSAGE:-}"
  if [ -z "$sw" ] && [ "$(uname -s 2>/dev/null)" = "Darwin" ]; then sw="$(sysctl -n vm.swapusage 2>/dev/null)"; fi
  [ -n "$sw" ] || return 1
  # vm.swapusage: "total = 2048.00M  used = 1031.25M  free = 1016.75M  (encrypted)"; prints "<total GB> <free GB>".
  # shellcheck disable=SC2046  # splitting the two numbers is the point
  set -- $(printf '%s' "$sw" | awk '
    function gb(v,  u) { u = substr(v, length(v)); if (u == "M") return v / 1024; if (u == "K") return v / 1048576; return v + 0 }
    { for (i = 1; i <= NF; i++) { if ($i == "total") t = gb($(i + 2)); if ($i == "free") f = gb($(i + 2)) } }
    END { if (t != "" && f != "") printf "%.2f %.2f\n", t, f }')
  [ $# -eq 2 ] || return 1
  if awk -v t="$1" -v f="$2" -v m="$minswap" 'BEGIN { exit !(t + 0 >= m + 0 && f + 0 < m + 0) }'; then
    _RL_WHY="free swap $2 GB is under $minswap GB"; return 0
  fi
  return 1
}

# shellcheck disable=SC2120  # called with no arguments; $* only names the caller in the info file
# run_lock_acquire: take the lock, then pass the gate. 0 = held (or skipped); 75 = gave up, nothing held.
run_lock_acquire() {
  _rl_skip && return 0
  local max="${KIT_TEST_LOCK_WAIT:-1800}" poll="${KIT_TEST_LOCK_POLL:-2}" gpoll="${KIT_SUITE_GATE_POLL:-30}"
  local waited=0 next_note=0 pid dir
  dir="${KIT_SUITE_LOCK:-$HOME/.local/state/mini-suite.lock}"
  if ! mkdir -p "$(dirname "$dir")" 2>/dev/null; then
    echo "run-lock: cannot create $(dirname "$dir"), running without the host lock" >&2; return 0
  fi
  _RL_DIR="$dir"
  while ! mkdir "$_RL_DIR" 2>/dev/null; do
    pid="$(_rl_info 1)"
    # ponytail: a pid recycled by an unrelated process reads as alive, and the mv takeover
    # can race a third taker; both end at the give-up timeout, never a failed run.
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null \
       && mv "$_RL_DIR" "$_RL_DIR.stale.$$" 2>/dev/null; then
      echo "run-lock: reclaimed a stale lock, holder pid $pid is gone" >&2
      rm -rf "$_RL_DIR.stale.$$"; continue
    fi
    if [ "$waited" -ge "$max" ]; then
      echo "run-lock: gave up after ${waited}s waiting for the host lock held by pid ${pid:-?}: $(_rl_info 2) (since $(_rl_info 3)); KIT_SUITE_LOCK=off skips it, KIT_TEST_LOCK_WAIT=<s> waits longer" >&2
      return 75
    fi
    if [ "$waited" -ge "$next_note" ]; then
      echo "waiting for test lock held by pid ${pid:-?}: $(_rl_info 2) (since $(_rl_info 3))" >&2
      next_note=$((waited + 60))
    fi
    sleep "$poll"; waited=$((waited + poll))
  done
  printf '%s\n%s\n%s\n' "$$" "${_RL_CMD:-$0 $*}" "$(date '+%F %T')" >"$_RL_DIR/info"
  next_note=0
  while _rl_busy; do
    if [ "$waited" -ge "$max" ]; then
      echo "run-lock: gave up after ${waited}s waiting for the host to calm down ($_RL_WHY); KIT_SUITE_LOCK=off skips the gate, KIT_TEST_LOCK_WAIT=<s> waits longer" >&2
      run_lock_release; return 75
    fi
    if [ "$waited" -ge "$next_note" ]; then
      echo "waiting for the host to calm down: $_RL_WHY (polling every ${gpoll}s)" >&2
      next_note=$((waited + 60))
    fi
    sleep "$gpoll"; waited=$((waited + gpoll))
  done
  export KIT_TEST_LOCK_HELD=1
  return 0
}

run_lock_exec() { # run_lock_exec <script> [args...]; returns 0 to run inline, else exits
  _rl_skip && return 0
  local script="$1"; shift
  _RL_CMD="$script $*" run_lock_acquire || exit $?
  [ -n "${KIT_TEST_LOCK_HELD:-}" ] || return 0 # run_lock_acquire ran without a lock
  local child
  trap 'run_lock_release' EXIT
  # `&` in a non-interactive shell starts the child with INT and QUIT ignored, and an ignored signal stays
  # ignored through every exec below it: each suite under run-all would inherit it, and a suite that signals
  # its own tool with INT would see it swallowed. perl resets both to default before the exec.
  if command -v perl >/dev/null 2>&1; then
    perl -e '$SIG{INT} = $SIG{QUIT} = "DEFAULT"; exec @ARGV or die "exec: $!"' bash "$script" "$@" <&0 &
  else
    bash "$script" "$@" <&0 &
  fi
  child=$!
  trap 'kill -TERM "$child" 2>/dev/null' INT TERM
  local rc
  wait "$child"; rc=$?
  if kill -0 "$child" 2>/dev/null; then wait "$child"; rc=$?; fi # a trapped signal cut the first wait short
  exit "$rc"
}
