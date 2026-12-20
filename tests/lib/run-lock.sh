#!/usr/bin/env bash
# run-lock.sh -- admission control for heavy kit test runs: one at a time per host, and not while swap is short.
#
# Several sessions on one machine ran the full suites at once beside CI VMs and swap filled.
# A rule in a worker spec stopped nobody. This is the same rule in code.
#
# Usage:
#   in-process (run-all.sh), once the run knows it will start more than one suite:
#     source "$KIT_DIR/tests/lib/run-lock.sh"
#     run_lock_acquire || exit $?        # 75 when it gave up waiting
#     trap '...; run_lock_release' EXIT  # in the runner's own EXIT trap
#   whole script (tests/test-wrap.sh), at the top, before any work:
#     source "$KIT_DIR/tests/lib/run-lock.sh"; run_lock_exec "$KIT_DIR/tests/<this>.sh" "$@"
#     The script is re-run as a child under the lock; the parent exits with the child's status.
#
# Order: take the lock, then wait while swap is short, holding the lock, so only one waiter polls.
# Swap is short on macOS when free swap is under KIT_SUITE_MIN_SWAP_GB (default 4) once the swap file has grown
# to that size (a small swap file is always "under 4 GB free" and says nothing about pressure). The load
# average never holds a run back. One budget, KIT_TEST_LOCK_WAIT seconds (default 1800), covers the lock wait
# and the swap wait together. When it runs out: one line saying what blocked the run, exit 75.
#
# Env: KIT_SUITE_LOCK=off|<path>  off skips the lock and the swap check; a path moves the lock (default
#                                 $HOME/.local/state/mini-suite.lock). CI skips both unless this is set.
#                                 The old KIT_TEST_LOCK=0 is gone: it was copied into every worker command and bypassed the rule.
#      KIT_TEST_LOCK_HELD         set by the holder; nested runners skip locking
#      KIT_TEST_LOCK_WAIT=<s>     give up after this long, exit 75 (default 1800)
#      KIT_TEST_LOCK_POLL=<s>     lock poll interval (default 2)
#      KIT_SUITE_GATE_POLL=<s>    swap poll interval (default 30)
#      KIT_SUITE_MIN_SWAP_GB      the swap floor
#      The three times are whole seconds. Anything else, or a poll of 0, uses the default and says so once.
#      Test seam: KIT_SUITE_SWAPUSAGE (a vm.swapusage line)
# The lock is a directory made with mkdir (atomic, and macOS has no flock command). It holds `info`: the holder
# pid, its command, its start time. A lock whose pid is dead is reclaimed with one log line. Every holder must
# write `info`: a lock with no holder pid that is over 2 minutes old is stale too, so a bare `mkdir` holder is
# not supported. Reclaiming runs under a kernel flock on <lock>.reclaim, so one waiter at a time does it.
# bash 3.2 compatible.

_RL_DIR=""

_rl_info() { sed -n "$1p" "$_RL_DIR/info" 2>/dev/null; } # 1=pid 2=command 3=start time

_rl_holder() {
  local pid
  pid="$(_rl_info 1)"
  if [ -n "$pid" ]; then echo "pid $pid: $(_rl_info 2) (since $(_rl_info 3))"
  else echo "$_RL_DIR, which has no holder info"; fi
}

# Release only what this shell took: the info pid must be ours.
run_lock_release() {
  [ -n "$_RL_DIR" ] && [ "$(_rl_info 1)" = "$$" ] && rm -rf "$_RL_DIR"
  return 0
}

_rl_skip() { # 0 when this run takes no lock and checks no swap
  [ "${KIT_SUITE_LOCK:-}" = "off" ] && return 0
  [ -n "${CI:-}" ] && [ -z "${KIT_SUITE_LOCK:-}" ] && return 0
  [ -n "${KIT_TEST_LOCK_HELD:-}" ] && return 0
  return 1
}

_rl_num() { # _rl_num <env name> <default> <minimum>: the value, or the default with one warning line
  local v="${!1:-}"
  case "$v" in
    '') echo "$2"; return ;;
    *[!0-9]*) ;;
    *) if [ "$((10#$v))" -ge "$3" ]; then echo "$((10#$v))"; return; fi ;;
  esac
  echo "run-lock: $1=$v is not a usable number of seconds, using $2" >&2
  echo "$2"
}

# _rl_stale: 0 when nobody holds the lock any more; prints why.
_rl_stale() {
  local pid
  pid="$(_rl_info 1)"
  if [ -n "$pid" ]; then
    kill -0 "$pid" 2>/dev/null && return 1
    # Read again now that the pid is dead: a holder that released and exited since the first read is gone.
    [ "$(_rl_info 1)" = "$pid" ] || return 1
    echo "holder pid $pid is gone"
  else
    [ -n "$(find "$_RL_DIR" -maxdepth 0 -type d -mmin +2 2>/dev/null)" ] || return 1
    echo "it has no holder info and is over 2 minutes old"
  fi
}

# Of many waiters that saw the same stale lock, the flock lets one in at a time, and each looks again before it
# removes anything. The kernel drops the flock if its holder dies, and nobody blocks on it. rmdir, not rm -r:
# KIT_SUITE_LOCK pointed at a real directory must not delete it.
_rl_reclaim() (
  perl -MFcntl=:flock -e 'open(F, ">&=9") && flock(F, LOCK_EX | LOCK_NB) or exit 1' || exit 1
  why="$(_rl_stale)" || exit 1
  rm -f "$_RL_DIR/info" && rmdir "$_RL_DIR" 2>/dev/null || exit 1
  echo "run-lock: reclaimed a stale lock, $why" >&2
) 9>>"$_RL_DIR.reclaim"

# _rl_busy: returns 0 and sets _RL_WHY when swap is too short to start a heavy run.
_rl_busy() {
  local minswap="${KIT_SUITE_MIN_SWAP_GB:-4}" sw
  case "$minswap" in ''|*[!0-9.]*) minswap=4 ;; esac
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
    _RL_WHY="swap has $2 GB free of $1 GB, under the $minswap GB floor"; return 0
  fi
  return 1
}

# shellcheck disable=SC2120  # called with no arguments; $* only names the caller in the info file
# run_lock_acquire: take the lock, then check swap. 0 = held (or skipped); 75 = gave up, nothing held.
run_lock_acquire() {
  _rl_skip && return 0
  local max poll gpoll dir waited=0 next_note=0 nap
  max="$(_rl_num KIT_TEST_LOCK_WAIT 1800 0)"
  poll="$(_rl_num KIT_TEST_LOCK_POLL 2 1)"
  gpoll="$(_rl_num KIT_SUITE_GATE_POLL 30 1)"
  dir="${KIT_SUITE_LOCK:-$HOME/.local/state/mini-suite.lock}"
  if ! mkdir -p "$(dirname "$dir")" 2>/dev/null; then
    echo "run-lock: cannot create $(dirname "$dir"), running without the host lock" >&2; return 0
  fi
  _RL_DIR="$dir"
  while ! mkdir "$_RL_DIR" 2>/dev/null; do
    # ponytail: a pid recycled by an unrelated process reads as alive; that ends at the give-up timeout.
    if _rl_stale >/dev/null && _rl_reclaim; then continue; fi
    if [ "$waited" -ge "$max" ]; then
      echo "run-lock: gave up after ${waited}s waiting for the host lock held by $(_rl_holder); KIT_SUITE_LOCK=off skips it, KIT_TEST_LOCK_WAIT=<s> waits longer" >&2
      return 75
    fi
    if [ "$waited" -ge "$next_note" ]; then
      echo "waiting for test lock held by $(_rl_holder)" >&2
      next_note=$((waited + 60))
    fi
    sleep "$poll"; waited=$((waited + poll))
  done
  printf '%s\n%s\n%s\n' "$$" "${_RL_CMD:-$0 $*}" "$(date '+%F %T')" >"$_RL_DIR/info"
  next_note=0
  while _rl_busy; do
    if [ "$waited" -ge "$max" ]; then
      echo "run-lock: gave up after ${waited}s waiting on swap: $_RL_WHY; KIT_SUITE_LOCK=off skips the check, KIT_TEST_LOCK_WAIT=<s> waits longer" >&2
      run_lock_release; return 75
    fi
    if [ "$waited" -ge "$next_note" ]; then
      echo "waiting on swap: $_RL_WHY (checking every ${gpoll}s)" >&2
      next_note=$((waited + 60))
    fi
    nap=$((max - waited)); [ "$nap" -lt "$gpoll" ] || nap="$gpoll" # never sleep past the budget
    sleep "$nap"; waited=$((waited + nap))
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
