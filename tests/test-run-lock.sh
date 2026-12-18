#!/usr/bin/env bash
# test-run-lock.sh -- the host admission control in tests/lib/run-lock.sh: the lock, the stale takeover,
# the opt-outs, the busy-host gate and the give-up. Uses a private lock path (KIT_SUITE_LOCK), never the real lock.
# modules under test: tests/lib/run-lock.sh lib/host/load-warn.sh
# shellcheck disable=SC2319  # chk takes the exit code of a test as an argument
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GREEN='\033[0;32m'; RED='\033[0;31m'; NC='\033[0m'
PASS=0; FAIL=0; TOTAL=0
chk() { # chk <label> <rc>
  TOTAL=$((TOTAL+1))
  if [ "$2" -eq 0 ] 2>/dev/null; then echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS+1))
  else echo -e "  ${RED}FAIL${NC} $1"; FAIL=$((FAIL+1)); fi
}
chk_has() { chk "$1" "$(printf '%s' "$2" | grep -qF -- "$3"; echo $?)"; }
chk_no()  { chk "$1" "$(printf '%s' "$2" | grep -qF -- "$3" && echo 1 || echo 0)"; }
chk_rc()  { chk "$1" "$([ "$2" = "$3" ]; echo $?)"; }

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/dk-run-lock-test.XXXXXX")" || exit 1
trap 'rm -rf "$TMPD"' EXIT
LOCK="$TMPD/lock"

# job.sh locks (run_lock_exec), then reports what it saw. hold.sh does the same and then holds for 2s.
for j in job hold; do
  cat >"$TMPD/$j.sh" <<EOF
#!/usr/bin/env bash
source "$KIT_DIR/tests/lib/run-lock.sh"
run_lock_exec "\$0" "\$@"
echo "ran held=\${KIT_TEST_LOCK_HELD:-unset} lock=\$([ -d "$LOCK" ] && echo present || echo absent)"
EOF
done
printf 'sleep 2\ntouch "%s/hold.done"\n' "$TMPD" >>"$TMPD/hold.sh"
echo 'if [ -f "'"$TMPD"'/hold.done" ]; then echo after-holder; fi' >>"$TMPD/job.sh"

# acq.sh takes the lock in-process (run_lock_acquire), the way run-all.sh and bin/test-affected do.
cat >"$TMPD/acq.sh" <<EOF
#!/usr/bin/env bash
source "$KIT_DIR/tests/lib/run-lock.sh"
trap 'run_lock_release' EXIT
run_lock_acquire; rc=\$?
echo "acquire rc=\$rc held=\${KIT_TEST_LOCK_HELD:-unset} holder_is_me=\$([ "\$(sed -n 1p "$LOCK/info" 2>/dev/null)" = "\$\$" ] && echo yes || echo no)"
exit "\$rc"
EOF

# run_job <env assignments...>: a clean environment plus the private lock path, a fast poll and a quiet host.
run_job() { env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD -u KIT_LOAD_STUB_FILE -u KIT_SUITE_SWAPUSAGE KIT_SUITE_LOCK="$LOCK" KIT_TEST_LOCK_POLL=1 KIT_SUITE_GATE_POLL=1 KIT_LOAD_STUB=0 "$@" bash "$TMPD/job.sh" 2>"$TMPD/err"; }
run_acq() { env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD -u KIT_LOAD_STUB_FILE -u KIT_SUITE_SWAPUSAGE KIT_SUITE_LOCK="$LOCK" KIT_TEST_LOCK_POLL=1 KIT_SUITE_GATE_POLL=1 KIT_LOAD_STUB=0 "$@" bash "$TMPD/acq.sh" 2>"$TMPD/err"; }
# fake_holder <pid>: a lock directory owned by <pid>.
fake_holder() { rm -rf "$LOCK"; mkdir "$LOCK"; printf '%s\nfake cmd\n2026-01-01 00:00:00\n' "$1" >"$LOCK/info"; }

echo "=== acquire and release ==="
out="$(run_job)"; rc=$?
chk "a lone run exits 0" "$rc"
chk_has "the child runs holding the lock" "$out" "ran held=1 lock=present"
chk "the lock is gone after the run" "$([ ! -d "$LOCK" ]; echo $?)"
chk_no "no wait line when the lock is free" "$(cat "$TMPD/err")" "waiting for test lock"
out="$(run_acq)"; rc=$?
chk "in-process acquire exits 0" "$rc"
chk_has "in-process acquire holds the lock as the caller's pid" "$out" "acquire rc=0 held=1 holder_is_me=yes"
chk "in-process release removes the lock at exit" "$([ ! -d "$LOCK" ]; echo $?)"
out="$(env -u CI -u KIT_SUITE_LOCK -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD HOME="$TMPD/home" KIT_LOAD_STUB=0 bash -c 'source "'"$KIT_DIR"'/tests/lib/run-lock.sh"; run_lock_acquire; ls -d "$HOME/.local/state/mini-suite.lock" && cat "$HOME/.local/state/mini-suite.lock/info" | sed -n 1p; run_lock_release; [ -d "$HOME/.local/state/mini-suite.lock" ] && echo still-there || echo released' 2>&1)"
chk_has "the default lock path is \$HOME/.local/state/mini-suite.lock" "$out" "/home/.local/state/mini-suite.lock"
chk "the info file holds a numeric holder pid" "$(printf '%s' "$out" | sed -n 2p | grep -qE '^[0-9]+$'; echo $?)"
chk_has "the default lock is released" "$out" "released"

echo
echo "=== a second run waits for the first ==="
env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD KIT_SUITE_LOCK="$LOCK" KIT_LOAD_STUB=0 bash "$TMPD/hold.sh" >/dev/null 2>&1 &
holder=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "$LOCK/info" ] && break; sleep 0.5; done
out="$(run_job KIT_TEST_LOCK_WAIT=30)"; rc=$?
wait "$holder"
chk "the waiter exits 0" "$rc"
chk_has "the waiter says who holds the lock" "$(cat "$TMPD/err")" "waiting for test lock held by pid"
chk_has "the waiter ran after the holder finished" "$out" "after-holder"
chk_has "the waiter ran under the lock" "$out" "ran held=1"
chk "the lock is gone at the end" "$([ ! -d "$LOCK" ]; echo $?)"

echo
echo "=== stale holder ==="
deadpid="$(bash -c 'echo $$')"
fake_holder "$deadpid"
out="$(run_job KIT_TEST_LOCK_WAIT=30)"; rc=$?
chk "a dead holder is taken over (exit 0)" "$rc"
chk_has "the takeover run held the lock" "$out" "ran held=1 lock=present"
chk_no "no wait line for a dead holder" "$(cat "$TMPD/err")" "waiting for test lock"
chk_has "the takeover logs the dead pid" "$(cat "$TMPD/err")" "reclaimed a stale lock, holder pid $deadpid is gone"
chk_rc "the takeover logs exactly one line" "$(grep -c 'reclaimed a stale lock' "$TMPD/err")" 1
chk "the lock is gone after the takeover" "$([ ! -d "$LOCK" ]; echo $?)"
fake_holder "$deadpid"
out="$(run_acq KIT_TEST_LOCK_WAIT=30)"; rc=$?
chk_has "in-process acquire reclaims a dead holder too" "$out" "acquire rc=0 held=1 holder_is_me=yes"

echo
echo "=== skips ==="
fake_holder "$$"
out="$(run_job KIT_TEST_LOCK_HELD=1 KIT_TEST_LOCK_WAIT=30)"; rc=$?
chk "a nested run (KIT_TEST_LOCK_HELD) skips locking" "$rc"
chk_has "the nested run ran at once" "$out" "ran held=1"
chk_no "the nested run did not wait" "$(cat "$TMPD/err")" "waiting for test lock"
out="$(run_job KIT_TEST_LOCK=0 KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk_rc "the old KIT_TEST_LOCK=0 no longer skips the lock (exit 75)" "$rc" 75
chk_has "and the run says who it waited for" "$(cat "$TMPD/err")" "waiting for test lock held by pid $$"
out="$(run_job KIT_SUITE_LOCK=off KIT_TEST_LOCK_WAIT=30 KIT_LOAD_STUB=99)"; rc=$?
chk "KIT_SUITE_LOCK=off skips locking" "$rc"
chk_has "KIT_SUITE_LOCK=off ran inline" "$out" "ran held=unset"
chk_no "KIT_SUITE_LOCK=off skips the busy-host gate too (load 99)" "$(cat "$TMPD/err")" "calm down"
chk "a skipped run leaves the other holder's lock alone" "$([ "$(sed -n 1p "$LOCK/info")" = "$$" ]; echo $?)"
# CI with no explicit lock path is skipped. The default path is under HOME, so HOME is private here.
rm -rf "${TMPD:?}/home"; mkdir -p "$TMPD/home/.local/state/mini-suite.lock"
printf '%s\nci probe\n2026-01-01 00:00:00\n' "$$" >"$TMPD/home/.local/state/mini-suite.lock/info"
out="$(env -u KIT_SUITE_LOCK -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD CI=1 HOME="$TMPD/home" KIT_TEST_LOCK_WAIT=30 KIT_LOAD_STUB=99 bash "$TMPD/job.sh" 2>"$TMPD/err")"; rc=$?
chk "CI skips locking" "$rc"
chk_has "CI ran inline" "$out" "ran held=unset"
chk_no "CI did not wait" "$(cat "$TMPD/err")" "waiting"
out="$(env -u KIT_SUITE_LOCK -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD -u CI HOME="$TMPD/home" KIT_TEST_LOCK_WAIT=1 KIT_TEST_LOCK_POLL=1 KIT_LOAD_STUB=0 bash "$TMPD/job.sh" 2>"$TMPD/err")"; rc=$?
chk_rc "without CI the default lock under HOME is honoured (another live holder: exit 75)" "$rc" 75
chk_has "the wait line names the default-path holder" "$(cat "$TMPD/err")" "ci probe"
out="$(env -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD CI=1 KIT_SUITE_LOCK="$LOCK" KIT_TEST_LOCK_WAIT=1 KIT_TEST_LOCK_POLL=1 KIT_LOAD_STUB=0 bash "$TMPD/job.sh" 2>"$TMPD/err")"; rc=$?
chk_rc "CI with an explicit KIT_SUITE_LOCK path still locks (held by another: exit 75)" "$rc" 75
rm -rf "${TMPD:?}/home"

echo
echo "=== give up with exit 75, not run anyway ==="
fake_holder "$$"
out="$(run_job KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk_rc "a timed-out wait exits 75" "$rc" 75
chk_no "the timed-out run did not run" "$out" "ran held"
chk_has "the wait line names the holder" "$(cat "$TMPD/err")" "waiting for test lock held by pid $$"
chk_has "the give-up line says what it waited for" "$(cat "$TMPD/err")" "gave up after 1s waiting for the host lock held by pid $$"
chk_has "the give-up line names the opt-out" "$(cat "$TMPD/err")" "KIT_SUITE_LOCK=off"
chk "a non-owner does not release the holder's lock" "$([ "$(sed -n 1p "$LOCK/info")" = "$$" ]; echo $?)"
out="$(run_acq KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk_rc "in-process acquire gives up with 75 too" "$rc" 75
chk "and leaves the holder's lock alone" "$([ "$(sed -n 1p "$LOCK/info")" = "$$" ]; echo $?)"

echo
echo "=== a plain mkdir/rmdir holder (no info file) ==="
# Another tool may take the lock with a bare mkdir and free it with a bare rmdir. Its dir has no info file, so
# it is never stale, the waiter must not write into it, and its rmdir must still work.
rm -rf "$LOCK"; mkdir "$LOCK"
out="$(run_job KIT_TEST_LOCK_WAIT=2)"; rc=$?
chk_rc "a bare-mkdir holder with no info file holds the run back (exit 75)" "$rc" 75
chk_has "the waiter reports the holder as unknown" "$(cat "$TMPD/err")" "waiting for test lock held by pid ?"
chk_no "the waiter does not reclaim it as stale" "$(cat "$TMPD/err")" "reclaimed"
chk "the waiter wrote nothing into the lock dir" "$([ -z "$(ls -A "$LOCK")" ]; echo $?)"
chk "so the holder's plain rmdir succeeds" "$(rmdir "$LOCK" 2>/dev/null; echo $?)"
out="$(run_acq KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk "after the holder's rmdir a run takes the lock again" "$([ "$rc" = 0 ]; echo $?)"
mkdir "$LOCK"
( sleep 2; rmdir "$LOCK"; echo $? >"$TMPD/rmdir.rc" ) &
holder=$!
out="$(run_job KIT_TEST_LOCK_WAIT=30)"; rc=$?
wait "$holder"
chk "a run waiting on a bare-mkdir holder goes ahead after its rmdir (exit 0)" "$rc"
chk_has "and runs under the lock" "$out" "ran held=1 lock=present"
chk_rc "the holder's rmdir succeeded (nothing of ours was in its dir)" "$(cat "$TMPD/rmdir.rc")" 0
chk "the lock is gone after the run" "$([ ! -d "$LOCK" ]; echo $?)"

echo
echo "=== the busy-host gate ==="
rm -rf "$LOCK"
LF="$TMPD/load"; echo 45 >"$LF"
( sleep 2; echo 5 >"$LF" ) &
lower=$!
out="$(run_job KIT_LOAD_STUB_FILE="$LF" KIT_TEST_LOCK_WAIT=30)"; rc=$?
wait "$lower"
chk "load 45 waits, load 5 lets it through (exit 0)" "$rc"
chk_has "the wait line names the load and the limit" "$(cat "$TMPD/err")" "waiting for the host to calm down: 1-min load 45 is 30 or more"
chk_has "the run went ahead once the load fell" "$out" "ran held=1 lock=present"
chk "the lock is gone after the gated run" "$([ ! -d "$LOCK" ]; echo $?)"
echo 45 >"$LF"
out="$(run_job KIT_LOAD_STUB_FILE="$LF" KIT_TEST_LOCK_WAIT=2)"; rc=$?
chk_rc "a load that never falls: exit 75" "$rc" 75
chk_has "the give-up line says it waited for the host and why" "$(cat "$TMPD/err")" "host to calm down (1-min load 45 is 30 or more)"
chk_no "the gated run did not run" "$out" "ran held"
chk "a gate give-up releases the lock it took" "$([ ! -d "$LOCK" ]; echo $?)"
echo 29.9 >"$LF"
out="$(run_job KIT_LOAD_STUB_FILE="$LF" KIT_TEST_LOCK_WAIT=2)"; rc=$?
chk "load 29.9 is under 30: runs" "$rc"
echo 30 >"$LF"
out="$(run_job KIT_LOAD_STUB_FILE="$LF" KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk_rc "load exactly 30 is busy: exit 75" "$rc" 75
out="$(run_job KIT_LOAD_STUB_FILE="$LF" KIT_SUITE_MAX_LOAD=50 KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk "KIT_SUITE_MAX_LOAD=50 lets load 30 through" "$rc"
out="$(run_job KIT_LOAD_STUB_FILE=/nonexistent/load KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk "an unreadable load does not block" "$rc"

echo
echo "=== the swap gate (macOS vm.swapusage) ==="
out="$(run_job KIT_SUITE_SWAPUSAGE='total = 8192.00M  used = 7000.00M  free = 1192.00M  (encrypted)' KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk_rc "an 8 GB swap file with 1.2 GB free is busy: exit 75" "$rc" 75
chk_has "the give-up line names the swap" "$(cat "$TMPD/err")" "free swap 1.16 GB is under 4 GB"
out="$(run_job KIT_SUITE_SWAPUSAGE='total = 10240.00M  used = 2048.00M  free = 8192.00M  (encrypted)' KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk "8 GB of free swap passes" "$rc"
out="$(run_job KIT_SUITE_SWAPUSAGE='total = 1024.00M  used = 900.00M  free = 124.00M  (encrypted)' KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk "a small swap file (1 GB total) is not pressure: passes" "$rc"
out="$(run_job KIT_SUITE_SWAPUSAGE='total = 0.00M  used = 0.00M  free = 0.00M' KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk "no swap file at all passes" "$rc"
out="$(run_job KIT_SUITE_SWAPUSAGE='total = 8.00G  used = 7.50G  free = 0.50G' KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk_rc "a G-suffixed reading is parsed (8 GB total, 0.5 GB free): exit 75" "$rc" 75
out="$(run_job KIT_SUITE_SWAPUSAGE='garbled' KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk "an unparseable swap line does not block" "$rc"
out="$(run_job KIT_SUITE_SWAPUSAGE='total = 8192.00M  used = 7000.00M  free = 1192.00M' KIT_SUITE_MIN_SWAP_GB=1 KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk "KIT_SUITE_MIN_SWAP_GB=1 lets 1.2 GB free through" "$rc"

echo
echo "=== the locked child gets default INT and QUIT ==="
# A non-interactive `&` starts the child with both ignored, and the dispositions are read back from the child
# itself with perl (a bash self-kill is no probe: bash ignores QUIT).
rm -rf "$LOCK"
cat >"$TMPD/disp.sh" <<EOF
#!/usr/bin/env bash
source "$KIT_DIR/tests/lib/run-lock.sh"
run_lock_exec "\$0" "\$@"
for s in INT QUIT; do
  perl -MPOSIX -e 'sigaction(&POSIX::SIG'"\$s"', undef, my \$o = POSIX::SigAction->new); print "'"\$s"'=", \$o->handler, "\n"'
done
EOF
out="$(env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD KIT_SUITE_LOCK="$LOCK" KIT_LOAD_STUB=0 bash "$TMPD/disp.sh" 2>&1)"
chk_has "INT is default in the locked child" "$out" "INT=DEFAULT"
chk_has "QUIT is default in the locked child" "$out" "QUIT=DEFAULT"

echo
if [ "$FAIL" -gt 0 ]; then echo "test-run-lock: $PASS passed, $FAIL FAILED of $TOTAL" >&2; exit 1; fi
echo "test-run-lock: all $PASS passed"
