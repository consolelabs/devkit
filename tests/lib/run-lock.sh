#!/usr/bin/env bash
# run-lock.sh -- admission control for big test runs (more than 20 suites): one at a time per host, and not
# while swap use is high.
#
# Several sessions on one machine ran the full suites at once beside CI VMs and swap filled.
# A rule in a worker spec stopped nobody. This is the same rule in code.
#
# Usage:
#   in-process (run-all.sh), once the run knows how many suites it will start (_RL_SUITES=<count>):
#     source "$KIT_DIR/tests/lib/run-lock.sh"
#     trap '...; run_lock_release' EXIT  # first, in the runner's own EXIT trap
#     run_lock_acquire || exit $?        # 75 when it gave up waiting
#   whole script (tests/test-wrap.sh), at the top, before any work:
#     source "$KIT_DIR/tests/lib/run-lock.sh"; run_lock_exec "$KIT_DIR/tests/<this>.sh" "$@"
#     The script is re-run as a child under the lock; the parent exits with the child's status.
#
# Order: take the lock, then wait while swap is high, holding the lock, so only one waiter polls.
# Swap is high on macOS when swap IN USE is at or above KIT_SUITE_MAX_SWAP_USED_GB (default 16). Free swap says
# nothing there: the system adds swap files on demand, so it stays small on a healthy host. The load average
# never holds a run back. One budget, KIT_TEST_LOCK_WAIT seconds (default 1800), covers the lock wait and the
# swap wait together. When it runs out: one line saying what blocked the run, exit 75.
#
# Env: KIT_SUITE_LOCK=off|<path>  off skips the lock and the swap check; an absolute path moves the lock (default
#                                 $HOME/.local/state/mini-suite.lock). Any other value warns and uses the
#                                 default. CI skips both unless this is set.
#                                 The old KIT_TEST_LOCK=0 is gone: it was copied into every worker command and bypassed the rule.
#      KIT_SUITE_LOCK_MIN=<n>     a run of fewer suites starts at once: no lock, no swap check (default 21)
#      KIT_TEST_LOCK_HELD         set by the holder; nested runners skip locking
#      KIT_TEST_LOCK_WAIT=<s>     give up after this long, exit 75 (default 1800)
#      KIT_TEST_LOCK_POLL=<s>     lock poll interval (default 2)
#      KIT_SUITE_GATE_POLL=<s>    swap poll interval (default 30)
#      KIT_SUITE_MAX_SWAP_USED_GB   the swap limit
#      The three times and the minimum are whole numbers. Anything else, or a poll or minimum of 0, uses the
#      default and says so once.
#      Test seam: KIT_SUITE_SWAPUSAGE (a vm.swapusage line)
# The lock is a directory made with one mkdir(2) call (atomic, and macOS has no flock command). It holds only `info`: the
# holder pid, its command, its start time. Two things are reclaimed, with one log line: a lock whose pid is
# dead, and an empty lock directory over 2 minutes old. Anything else at the path (other files, a symlink, a
# plain file, an `info` with no number) is never touched; the run waits, names the path, and gives up.
# Reclaiming runs under a kernel flock on <lock>.reclaim, so one waiter at a time does it.
# bash 3.2 compatible.

_RL_DIR=""
RUN_LOCK_MIN_SUITES=21 # a run that starts this many suites or more is big and takes turns

# _rl_mkdir: a copy of atomic_mkdir in lib/host/atomic-mkdir.sh, which says why it is not mkdir(1). A copy,
# because fixtures run this file in trees that have no lib/. Change both.
_rl_mkdir() {
  if command -v perl >/dev/null 2>&1; then
    perl -e '$SIG{$_} = "IGNORE" for qw(INT TERM HUP); mkdir $ARGV[0] or exit 1' -- "$1"
  else
    mkdir "$1"
  fi
}

_rl_info() { sed -n "$1p" "$_RL_DIR/info" 2>/dev/null; } # 1=pid 2=command 3=start time

# _rl_pid: the holder pid, only when the path is a real directory holding nothing but a regular file `info`
# whose first line is a number.
_rl_pid() {
  local pid
  [ -d "$_RL_DIR" ] && [ ! -L "$_RL_DIR" ] && [ -f "$_RL_DIR/info" ] && [ ! -L "$_RL_DIR/info" ] || return 1
  [ "$(ls -A "$_RL_DIR" 2>/dev/null)" = "info" ] || return 1
  pid="$(_rl_info 1)"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  echo "$pid"
}

_rl_holder() {
  local pid
  if pid="$(_rl_pid)"; then echo "pid $pid: $(_rl_info 2) (since $(_rl_info 3))"
  else echo "$_RL_DIR, which is not a lock with a holder pid"; fi
}

# Release only what this shell took: the info pid must be ours.
run_lock_release() {
  [ -n "$_RL_DIR" ] && [ "$(_rl_info 1)" = "$$" ] || return 0
  rm -f "$_RL_DIR/info"; rmdir "$_RL_DIR" 2>/dev/null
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
  echo "run-lock: $1=$v is not a usable number, using $2" >&2
  echo "$2"
}

# _rl_stale: 0 when the path holds a lock nobody owns any more; prints why.
_rl_stale() {
  local pid
  if pid="$(_rl_pid)"; then
    kill -0 "$pid" 2>/dev/null && return 1
    # Read again now that the pid is dead: a holder that released and exited since the first read is gone.
    [ "$(_rl_pid)" = "$pid" ] || return 1
    echo "holder pid $pid is gone"
  else
    [ -d "$_RL_DIR" ] && [ ! -L "$_RL_DIR" ] && [ -z "$(ls -A "$_RL_DIR" 2>/dev/null)" ] || return 1
    [ -n "$(find "$_RL_DIR" -maxdepth 0 -mmin +2 2>/dev/null)" ] || return 1
    echo "it is empty and over 2 minutes old"
  fi
}

# Of many waiters that saw the same stale lock, the flock lets one in at a time, and each looks again before it
# removes anything. The kernel drops the flock if its holder dies, and nobody blocks on it.
_rl_reclaim() (
  perl -MFcntl=:flock -e 'open(F, ">&=9") && flock(F, LOCK_EX | LOCK_NB) or exit 1' || exit 1
  why="$(_rl_stale)" || exit 1
  rm -f "$_RL_DIR/info" && rmdir "$_RL_DIR" 2>/dev/null || exit 1
  echo "run-lock: reclaimed a stale lock, $why" >&2
) 9>>"$_RL_DIR.reclaim"

# _rl_busy: returns 0 and sets _RL_WHY when too much swap is in use to start a heavy run.
_rl_busy() {
  local max="${KIT_SUITE_MAX_SWAP_USED_GB:-16}" sw used
  case "$max" in ''|*[!0-9.]*) max=16 ;; esac
  sw="${KIT_SUITE_SWAPUSAGE:-}"
  if [ -z "$sw" ] && [ "$(uname -s 2>/dev/null)" = "Darwin" ]; then sw="$(sysctl -n vm.swapusage 2>/dev/null)"; fi
  # vm.swapusage: "total = 2048.00M  used = 1031.25M  free = 1016.75M  (encrypted)"; prints used in GB.
  used="$(printf '%s' "$sw" | awk '{ for (i = 1; i <= NF; i++) if ($i == "used") {
    v = $(i + 2); u = substr(v, length(v)); g = v + 0; if (u == "M") g /= 1024; if (u == "K") g /= 1048576
    printf "%.2f", g } }')"
  [ -n "$used" ] && awk -v u="$used" -v m="$max" 'BEGIN { exit !(u + 0 >= m + 0) }' || return 1
  _RL_WHY="$used GB of swap in use, limit $max GB"
}

# _rl_path: KIT_SUITE_LOCK when it is an absolute path whose parent can be made, else the default. 1 when
# even the default has no parent.
_rl_path() {
  local def="$HOME/.local/state/mini-suite.lock" p="${KIT_SUITE_LOCK:-}"
  if [ -n "$p" ]; then
    while [ "$p" != "${p%/}" ]; do p="${p%/}"; done
    case "$p" in /*) mkdir -p "${p%/*}/" 2>/dev/null && { echo "$p"; return 0; } ;; esac
    echo "run-lock: KIT_SUITE_LOCK=$KIT_SUITE_LOCK is not 'off' or a usable absolute path, using $def" >&2
  fi
  echo "$def"
  mkdir -p "${def%/*}" 2>/dev/null
}

# shellcheck disable=SC2120  # called with no arguments; $* only names the caller in the info file
# run_lock_acquire: take the lock, then check swap. 0 = held (or skipped); 75 = gave up, nothing held.
run_lock_acquire() {
  _rl_skip && return 0
  local min big max poll gpoll dir cmd got sig waited=0 next_note=0 nap
  min="$(_rl_num KIT_SUITE_LOCK_MIN "$RUN_LOCK_MIN_SUITES" 1)"
  [ "${_RL_SUITES:-$min}" -ge "$min" ] || return 0 # a smaller run starts at once; no count means big
  big="big test runs (more than $((min - 1)) suites) take turns"
  max="$(_rl_num KIT_TEST_LOCK_WAIT 1800 0)"
  poll="$(_rl_num KIT_TEST_LOCK_POLL 2 1)"
  gpoll="$(_rl_num KIT_SUITE_GATE_POLL 30 1)"
  if ! dir="$(_rl_path)"; then
    echo "run-lock: cannot create the parent of $dir, running without the host lock" >&2; return 0
  fi
  _RL_DIR="$dir" cmd="${_RL_CMD:-$0 $*}"
  while :; do
    # A signal between mkdir and the info write would leave a lock nobody owns. Hold it until the write is
    # done, then send it again, so the runner's EXIT trap releases the lock.
    got="" sig=""
    trap 'sig=INT' INT; trap 'sig=TERM' TERM; trap 'sig=HUP' HUP
    if _rl_mkdir "$_RL_DIR" 2>/dev/null; then got=1; printf '%s\n%s\n%s\n' "$$" "$cmd" "$(date '+%F %T')" >"$_RL_DIR/info"; fi
    trap - INT TERM HUP
    [ -z "$sig" ] || kill -"$sig" "$$"
    [ -z "$got" ] || break
    # ponytail: a pid recycled by an unrelated process reads as alive; that ends at the give-up timeout.
    if _rl_stale >/dev/null && _rl_reclaim; then continue; fi
    if [ "$waited" -ge "$max" ]; then
      echo "run-lock: gave up after ${waited}s waiting for the host lock held by $(_rl_holder); KIT_SUITE_LOCK=off skips it, KIT_TEST_LOCK_WAIT=<s> waits longer" >&2
      return 75
    fi
    if [ "$waited" -ge "$next_note" ]; then
      echo "waiting for test lock held by $(_rl_holder); $big" >&2
      next_note=$((waited + 60))
    fi
    sleep "$poll"; waited=$((waited + poll))
  done
  next_note=0
  while _rl_busy; do
    if [ "$waited" -ge "$max" ]; then
      echo "run-lock: gave up after ${waited}s waiting on swap: $_RL_WHY; KIT_SUITE_LOCK=off skips the check, KIT_TEST_LOCK_WAIT=<s> waits longer" >&2
      run_lock_release; return 75
    fi
    if [ "$waited" -ge "$next_note" ]; then
      echo "waiting on swap: $_RL_WHY (checking every ${gpoll}s); $big" >&2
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
  trap 'run_lock_release' EXIT # before the lock is taken: a signal during the swap wait releases it
  _RL_CMD="$script $*" run_lock_acquire || exit $?
  [ -n "${KIT_TEST_LOCK_HELD:-}" ] || return 0 # run_lock_acquire ran without a lock
  local child
  # `&` in a non-interactive shell starts the child with INT and QUIT ignored, and an ignored signal stays
  # ignored through every exec below it: each suite under run-all would inherit it, and a suite that signals
  # its own tool with INT would see it swallowed. perl resets both to default before the exec.
  if command -v perl >/dev/null 2>&1; then
    perl -e '$SIG{INT} = $SIG{QUIT} = "DEFAULT"; exec @ARGV or die "exec: $!"' bash "$script" "$@" <&0 &
  else
    bash "$script" "$@" <&0 &
  fi
  child=$!
  trap 'kill -TERM "$child" 2>/dev/null' INT TERM HUP
  local rc
  wait "$child"; rc=$?
  if kill -0 "$child" 2>/dev/null; then wait "$child"; rc=$?; fi # a trapped signal cut the first wait short
  exit "$rc"
}
