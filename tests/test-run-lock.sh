#!/usr/bin/env bash
# test-run-lock.sh -- the host admission control in tests/lib/run-lock.sh: the lock, the stale takeover, the
# opt-outs, the swap check, the wait times and the give-up. Uses a private lock path (KIT_SUITE_LOCK), never the real lock.
# modules under test: tests/lib/run-lock.sh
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
# Every case starts with a healthy swap reading, so a host that is swapping cannot change a result.
export KIT_SUITE_SWAPUSAGE='total = 0.00M  used = 0.00M  free = 0.00M'
HIGH_SWAP='total = 28672.00M  used = 27648.00M  free = 1024.00M  (encrypted)'

# await <command...>: poll until the command succeeds. The 60 s cap only stops a broken run from hanging.
await() { local n=600; while ! "$@" >/dev/null 2>&1; do n=$((n - 1)); [ "$n" -gt 0 ] || return 1; sleep 0.1; done; }

# job.sh locks (run_lock_exec), then reports what it saw. hold.sh does the same and then holds until a second
# run says it is waiting.
for j in job hold; do
  cat >"$TMPD/$j.sh" <<EOF
#!/usr/bin/env bash
source "$KIT_DIR/tests/lib/run-lock.sh"
run_lock_exec "\$0" "\$@"
echo "ran held=\${KIT_TEST_LOCK_HELD:-unset} lock=\$([ -d "$LOCK" ] && echo present || echo absent)"
EOF
done
printf 'n=0; while ! grep -q "waiting for test lock" "%s/err" 2>/dev/null && [ "$n" -lt 600 ]; do sleep 0.1; n=$((n + 1)); done\ntouch "%s/hold.done"\n' "$TMPD" "$TMPD" >>"$TMPD/hold.sh"
echo 'if [ -f "'"$TMPD"'/hold.done" ]; then echo after-holder; fi' >>"$TMPD/job.sh"

# acq.sh takes the lock in-process (run_lock_acquire), the way run-all.sh does.
cat >"$TMPD/acq.sh" <<EOF
#!/usr/bin/env bash
source "$KIT_DIR/tests/lib/run-lock.sh"
trap 'run_lock_release' EXIT
run_lock_acquire; rc=\$?
echo "acquire rc=\$rc held=\${KIT_TEST_LOCK_HELD:-unset} holder_is_me=\$([ "\$(sed -n 1p "$LOCK/info" 2>/dev/null)" = "\$\$" ] && echo yes || echo no)"
exit "\$rc"
EOF

# run_job <env assignments...>: a clean environment plus the private lock path, a fast poll and healthy swap.
run_job() { env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD KIT_SUITE_LOCK="$LOCK" KIT_TEST_LOCK_POLL=1 KIT_SUITE_GATE_POLL=1 "$@" bash "$TMPD/job.sh" 2>"$TMPD/err"; }
run_acq() { env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD KIT_SUITE_LOCK="$LOCK" KIT_TEST_LOCK_POLL=1 KIT_SUITE_GATE_POLL=1 "$@" bash "$TMPD/acq.sh" 2>"$TMPD/err"; }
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
out="$(env -u CI -u KIT_SUITE_LOCK -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD HOME="$TMPD/home" bash -c 'source "'"$KIT_DIR"'/tests/lib/run-lock.sh"; run_lock_acquire; ls -d "$HOME/.local/state/mini-suite.lock" && cat "$HOME/.local/state/mini-suite.lock/info" | sed -n 1p; run_lock_release; [ -d "$HOME/.local/state/mini-suite.lock" ] && echo still-there || echo released' 2>&1)"
chk_has "the default lock path is \$HOME/.local/state/mini-suite.lock" "$out" "/home/.local/state/mini-suite.lock"
chk "the info file holds a numeric holder pid" "$(printf '%s' "$out" | sed -n 2p | grep -qE '^[0-9]+$'; echo $?)"
chk_has "the default lock is released" "$out" "released"

echo
echo "=== a second run waits for the first ==="
: >"$TMPD/err" # hold.sh reads it for the waiter's line, so nothing older may be in it
env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD KIT_SUITE_LOCK="$LOCK" bash "$TMPD/hold.sh" >/dev/null 2>&1 &
holder=$!
await test -f "$LOCK/info"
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
out="$(run_job KIT_SUITE_LOCK=off KIT_TEST_LOCK_WAIT=30 KIT_SUITE_SWAPUSAGE="$HIGH_SWAP")"; rc=$?
chk "KIT_SUITE_LOCK=off skips locking" "$rc"
chk_has "KIT_SUITE_LOCK=off ran inline" "$out" "ran held=unset"
chk_no "KIT_SUITE_LOCK=off skips the swap check too" "$(cat "$TMPD/err")" "swap"
chk "a skipped run leaves the other holder's lock alone" "$([ "$(sed -n 1p "$LOCK/info")" = "$$" ]; echo $?)"
# CI with no explicit lock path is skipped. The default path is under HOME, so HOME is private here.
rm -rf "${TMPD:?}/home"; mkdir -p "$TMPD/home/.local/state/mini-suite.lock"
printf '%s\nci probe\n2026-01-01 00:00:00\n' "$$" >"$TMPD/home/.local/state/mini-suite.lock/info"
out="$(env -u KIT_SUITE_LOCK -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD CI=1 HOME="$TMPD/home" KIT_TEST_LOCK_WAIT=30 KIT_SUITE_SWAPUSAGE="$HIGH_SWAP" bash "$TMPD/job.sh" 2>"$TMPD/err")"; rc=$?
chk "CI skips locking" "$rc"
chk_has "CI ran inline" "$out" "ran held=unset"
chk_no "CI did not wait" "$(cat "$TMPD/err")" "waiting"
out="$(env -u KIT_SUITE_LOCK -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD -u CI HOME="$TMPD/home" KIT_TEST_LOCK_WAIT=1 KIT_TEST_LOCK_POLL=1 bash "$TMPD/job.sh" 2>"$TMPD/err")"; rc=$?
chk_rc "without CI the default lock under HOME is honoured (another live holder: exit 75)" "$rc" 75
chk_has "the wait line names the default-path holder" "$(cat "$TMPD/err")" "ci probe"
out="$(env -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD CI=1 KIT_SUITE_LOCK="$LOCK" KIT_TEST_LOCK_WAIT=1 KIT_TEST_LOCK_POLL=1 bash "$TMPD/job.sh" 2>"$TMPD/err")"; rc=$?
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
echo "=== an empty lock directory ==="
# A holder that died between mkdir and its info write leaves an empty directory. It is waited on while young
# and reclaimed once it is over 2 minutes old.
rm -rf "$LOCK"; mkdir "$LOCK"
out="$(run_job KIT_TEST_LOCK_WAIT=2)"; rc=$?
chk_rc "a fresh empty lock holds the run back (exit 75)" "$rc" 75
chk_has "the wait line names the path" "$(cat "$TMPD/err")" "waiting for test lock held by $LOCK, which is not a lock with a holder pid"
chk "the fresh lock is left alone" "$([ -d "$LOCK" ]; echo $?)"
touch -t 202001010000 "$LOCK"
out="$(run_job KIT_TEST_LOCK_WAIT=2)"; rc=$?
chk "an old empty lock is reclaimed (exit 0)" "$rc"
chk_has "and the run holds the lock" "$out" "ran held=1 lock=present"
chk_rc "with exactly one log line" "$(grep -c 'reclaimed a stale lock, it is empty' "$TMPD/err")" 1

echo
echo "=== a path this script did not make is never touched ==="
F="$TMPD/foreign"
# snap: every file, link and directory under F with the content of each file.
snap() { (cd "$F" && find . \( -type f -o -type l -o -type d \) | sort && find . -type f | sort | xargs cat); }
foreign() { # foreign <label>: the run waits on $FL, names it, gives up with 75, and nothing under F changes
  local before after
  before="$(snap)"
  out="$(run_job KIT_SUITE_LOCK="$FL" KIT_TEST_LOCK_WAIT=1)"; rc=$?
  after="$(snap)"
  chk_rc "$1: gives up (exit 75)" "$rc" 75
  chk_has "$1: the wait line names the path" "$(cat "$TMPD/err")" "held by $FL, which is not a lock with a holder pid"
  chk "$1: nothing changed" "$([ "$before" = "$after" ]; echo $?)"
}
FL="$F/l"
rm -rf "$F"; mkdir -p "$FL"; echo "My notes" >"$FL/info"; touch -t 202001010000 "$FL"
foreign "a folder with only a text file named info"
rm -rf "$F"; mkdir -p "$FL"; : >"$FL/info"; touch -t 202001010000 "$FL"
foreign "a folder with only an empty info file"
rm -rf "$F"; mkdir -p "$FL"; echo "$deadpid" >"$FL/info"; echo keep >"$FL/other"; touch -t 202001010000 "$FL"
foreign "a dead-pid info beside another file"
rm -rf "$F"; mkdir -p "$F/real"; echo "$deadpid" >"$F/real/info"; ln -s "$F/real" "$FL"
foreign "a symlink to a folder"
rm -rf "$F"; mkdir -p "$FL"; echo "$deadpid" >"$F/target"; ln -s "$F/target" "$FL/info"
foreign "an info that is a symlink"
rm -rf "$F"; mkdir -p "$F"; echo data >"$FL"
foreign "a plain file"

echo
echo "=== KIT_SUITE_LOCK values ==="
H="$TMPD/vhome"; D="$H/.local/state/mini-suite.lock"
for bad in relative/lock -lock / . ..; do
  rm -rf "$H"; mkdir -p "$D"; printf '%s\ndefault holder\nx\n' "$$" >"$D/info"
  out="$(cd "$TMPD" && run_job HOME="$H" KIT_SUITE_LOCK="$bad" KIT_TEST_LOCK_WAIT=1)"; rc=$?
  chk_rc "'$bad': the default lock is used, so its holder blocks (exit 75)" "$rc" 75
  chk_rc "'$bad': one warning line" "$(grep -c 'is not .off. or a usable absolute path' "$TMPD/err")" 1
done
rm -rf "$H"
out="$(run_job HOME="$H" KIT_SUITE_LOCK="/dev/null/x/lock" KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk_has "a path under a file still runs under a lock" "$out" "ran held=1"
fake_holder "$deadpid"
out="$(run_job KIT_SUITE_LOCK="$LOCK//" KIT_TEST_LOCK_WAIT=2)"; rc=$?
chk "trailing slashes: a dead lock is still reclaimed (exit 0)" "$rc"
chk "and nothing is left inside or at the lock path" "$([ ! -e "$LOCK" ]; echo $?)"

echo
echo "=== signals release the lock ==="
# signalled <signal> <target: group|pid> <script> [env...]: start the script waiting on high swap, signal it.
signalled() {
  local sig="$1" target="$2" script="$3" p; shift 3
  rm -rf "$LOCK"; : >"$TMPD/serr"
  set -m
  env -u CI -u KIT_TEST_LOCK_HELD KIT_SUITE_LOCK="$LOCK" KIT_SUITE_GATE_POLL=10 KIT_TEST_LOCK_WAIT=60 KIT_SUITE_SWAPUSAGE="$HIGH_SWAP" "$@" \
    perl -e '$SIG{$_} = "DEFAULT" for qw(INT TERM HUP); exec @ARGV' bash "$script" >/dev/null 2>"$TMPD/serr" &
  p=$!
  set +m
  await grep -q 'waiting on swap' "$TMPD/serr"
  # Signal once the run is inside its sleep: bash can drop an INT that lands as it forks the child.
  await pgrep -g "$p" -x sleep
  if [ "$target" = group ]; then kill -"$sig" -- "-$p" 2>/dev/null; else kill -"$sig" "$p" 2>/dev/null; fi
  wait "$p" 2>/dev/null; rc=$?
  chk "$sig to the $target during the swap wait: it was waiting" "$(grep -q 'waiting on swap' "$TMPD/serr"; echo $?)"
  chk "$sig to the $target: the run ended (rc=$rc) and the lock is gone" "$([ "$rc" -ne 0 ] && [ "$rc" -ne 75 ] && [ ! -e "$LOCK" ]; echo $?)"
}
for s in INT TERM HUP; do signalled "$s" group "$TMPD/job.sh"; done
signalled TERM pid "$TMPD/job.sh"
# A signal that lands after mkdir and before the info write: date runs exactly there.
cat >"$TMPD/early.sh" <<EOF
#!/usr/bin/env bash
source "$KIT_DIR/tests/lib/run-lock.sh"
trap 'run_lock_release' EXIT
date() { kill -"\$SIG" \$\$; command date "\$@"; }
run_lock_acquire
echo survived
EOF
for s in INT TERM HUP; do
  rm -rf "$LOCK"
  out="$(env -u CI -u KIT_TEST_LOCK_HELD KIT_SUITE_LOCK="$LOCK" SIG="$s" perl -e '$SIG{$_} = "DEFAULT" for qw(INT TERM HUP); exec @ARGV' bash "$TMPD/early.sh" 2>"$TMPD/err")"; rc=$?
  chk "$s between mkdir and the info write: the run ends and leaves no lock (rc=$rc)" "$([ "$rc" -ne 0 ] && [ ! -e "$LOCK" ]; echo $?)"
  chk_no "$s: it did not carry on" "$out" "survived"
done
rm -rf "$LOCK"

echo
echo "=== a wait time that is not a number ==="
# bounded <env...>: the job under an outer 20 s alarm, so a wait that never ends is a failure, not a hang.
bounded() { env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD KIT_SUITE_LOCK="$LOCK" KIT_TEST_LOCK_POLL=1 KIT_SUITE_GATE_POLL=1 "$@" perl -e 'alarm 20; exec @ARGV' bash "$TMPD/job.sh" 2>"$TMPD/err"; }
for var in KIT_TEST_LOCK_WAIT KIT_TEST_LOCK_POLL KIT_SUITE_GATE_POLL; do
  rm -rf "$LOCK"
  out="$(bounded "$var=2s")"; rc=$?
  chk "$var=2s: the run still goes (exit 0)" "$rc"
  chk_rc "$var=2s: one warning line" "$(grep -c "run-lock: $var=2s is not a usable number, using " "$TMPD/err")" 1
done
fake_holder "$$"; : >"$TMPD/err"
( await grep -q 'waiting for test lock' "$TMPD/err"; rm -rf "$LOCK" ) &
freer=$!
out="$(bounded KIT_TEST_LOCK_WAIT=2s)"; rc=$?
wait "$freer"
chk "a bad wait time with a held lock waits on the default, then runs (exit 0)" "$rc"
chk_has "it did wait for the holder" "$(cat "$TMPD/err")" "waiting for test lock held by pid $$"
chk_no "no shell error from the bad value" "$(cat "$TMPD/err")" "integer expected"
fake_holder "$$"
out="$(bounded KIT_TEST_LOCK_POLL=0 KIT_TEST_LOCK_WAIT=3)"; rc=$?
chk_rc "a lock poll of 0 does not spin: the wait still ends (exit 75)" "$rc" 75
chk_has "and says it used the default" "$(cat "$TMPD/err")" "KIT_TEST_LOCK_POLL=0 is not a usable number, using 2"
rm -rf "$LOCK"
out="$(bounded KIT_SUITE_GATE_POLL=0 KIT_TEST_LOCK_WAIT=3 KIT_SUITE_SWAPUSAGE="$HIGH_SWAP")"; rc=$?
chk_rc "a swap poll of 0 does not spin, and the default 30 s poll still keeps a 3 s budget (exit 75)" "$rc" 75
chk_has "it gave up after the budget" "$(cat "$TMPD/err")" "gave up after 3s waiting on swap"

echo
echo "=== many waiters on one dead lock ==="
# Each waiter stops right after it first sees the holder pid is dead until all 8 have seen it, then waiter N
# stalls N x 0.2 s more, so they act one after another. A holder lets go only once all 8 have acted. Each
# records how many waiters hold the lock beside it.
cat >"$TMPD/race.sh" <<EOF
#!/usr/bin/env bash
source "$KIT_DIR/tests/lib/run-lock.sh"
# all <dir>: wait until 8 waiters have left their mark in it (60 s cap against a hang).
all() { local n=0; while [ "\$(ls "$TMPD/\$1" | wc -l)" -lt 8 ] && [ "\$n" -lt 1200 ]; do sleep 0.05; n=\$((n + 1)); done; }
kill() {
  builtin kill "\$@"; local r=\$?
  [ "\$r" -ne 0 ] || return 0
  : >"$TMPD/seen/\$\$"; all seen
  sleep "\$STALL"; : >"$TMPD/acted/\$\$"
  return "\$r"
}
run_lock_acquire || exit \$?
mkdir "$TMPD/in/\$\$"
ls "$TMPD/in" | wc -l | tr -d ' ' >>"$TMPD/held.log"
all acted
rmdir "$TMPD/in/\$\$"
run_lock_release
EOF
rm -rf "$LOCK"; mkdir -p "$TMPD/in" "$TMPD/seen" "$TMPD/acted"; : >"$TMPD/held.log"; : >"$TMPD/race.err"
fake_holder "$deadpid"
pids=""
for n in 1 2 3 4 5 6 7 8; do
  env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD KIT_SUITE_LOCK="$LOCK" KIT_TEST_LOCK_POLL=1 KIT_TEST_LOCK_WAIT=60 \
    STALL="$(awk -v n="$n" 'BEGIN { print n * 0.2 }')" bash "$TMPD/race.sh" 2>>"$TMPD/race.err" &
  pids="$pids $!"
done
failed=0
for p in $pids; do wait "$p" || failed=$((failed + 1)); done
ran="$(wc -l <"$TMPD/held.log" | tr -d ' ')"
most="$(sort -n "$TMPD/held.log" | tail -1)"
echo "  8 waiters: $ran held the lock, at most $most at the same time, $failed failed"
chk_rc "all 8 waiters got the lock in turn" "$ran" 8
chk_rc "never more than 1 held it at the same time" "$most" 1
chk_rc "the dead lock was reclaimed exactly once" "$(grep -c 'reclaimed a stale lock' "$TMPD/race.err")" 1

echo
echo "=== the load average never holds a run back ==="
rm -rf "$LOCK"
out="$(run_job KIT_LOAD_STUB=99 KIT_TEST_LOCK_WAIT=1)"; rc=$?
chk "load 99: the run starts at once (exit 0)" "$rc"
chk_has "under the lock" "$out" "ran held=1 lock=present"
chk_no "and prints no wait line" "$(cat "$TMPD/err")" "waiting"

echo
echo "=== the swap gate (macOS vm.swapusage): swap in use ==="
swap_job() { out="$(run_job KIT_SUITE_SWAPUSAGE="$1" KIT_TEST_LOCK_WAIT=1 "${@:2}")"; rc=$?; }
swap_job 'total = 3072.00M  used = 1740.80M  free = 1331.20M  (encrypted)'
chk "total 3 GB, used 1.7: runs at once" "$([ "$rc" = 0 ] && ! grep -q waiting "$TMPD/err"; echo $?)"
swap_job 'total = 10240.00M  used = 8908.80M  free = 1331.20M  (encrypted)'
chk "total 10 GB, used 8.7: runs at once" "$([ "$rc" = 0 ] && ! grep -q waiting "$TMPD/err"; echo $?)"
swap_job "$HIGH_SWAP"
chk_rc "total 28 GB, used 27: waits, then exit 75" "$rc" 75
chk_has "the wait line shows used swap and the limit" "$(cat "$TMPD/err")" "waiting on swap: 27.00 GB of swap in use, limit 16 GB"
chk_has "the give-up line shows them too" "$(cat "$TMPD/err")" "gave up after 1s waiting on swap: 27.00 GB of swap in use, limit 16 GB"
chk "a swap give-up releases the lock it took" "$([ ! -d "$LOCK" ]; echo $?)"
swap_job 'total = 20.00G  used = 16.00G  free = 4.00G'
chk_rc "used exactly 16 GB waits" "$rc" 75
swap_job "$HIGH_SWAP" KIT_SUITE_MAX_SWAP_USED_GB=30
chk "KIT_SUITE_MAX_SWAP_USED_GB=30 lets 27 GB through" "$rc"
swap_job 'garbled'
chk "an unparseable swap line does not block" "$rc"
# Used swap drops while the run waits. uname and sysctl are replaced, so the case is the same on Linux.
echo 'total = 28672.00M  used = 27648.00M  free = 1024.00M' >"$TMPD/swapfile"
cat >"$TMPD/drop.sh" <<EOF
#!/usr/bin/env bash
source "$KIT_DIR/tests/lib/run-lock.sh"
uname() { echo Darwin; }
sysctl() { cat "$TMPD/swapfile"; }
trap 'run_lock_release' EXIT
run_lock_acquire || exit \$?
echo started
EOF
: >"$TMPD/err"
( await grep -q 'waiting on swap' "$TMPD/err"; echo 'total = 28672.00M  used = 15360.00M  free = 13312.00M' >"$TMPD/swapfile" ) &
dropper=$!
out="$(env -u CI -u KIT_TEST_LOCK_HELD -u KIT_SUITE_SWAPUSAGE KIT_SUITE_LOCK="$LOCK" KIT_SUITE_GATE_POLL=1 KIT_TEST_LOCK_WAIT=60 bash "$TMPD/drop.sh" 2>"$TMPD/err")"; rc=$?
wait "$dropper"
chk "used swap drops below 16 while waiting: the run starts (exit 0)" "$([ "$rc" = 0 ] && [ "$out" = started ]; echo $?)"
chk_has "it had been waiting on swap" "$(cat "$TMPD/err")" "waiting on swap: 27.00 GB of swap in use"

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
out="$(env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD KIT_SUITE_LOCK="$LOCK" bash "$TMPD/disp.sh" 2>&1)"
chk_has "INT is default in the locked child" "$out" "INT=DEFAULT"
chk_has "QUIT is default in the locked child" "$out" "QUIT=DEFAULT"

echo
if [ "$FAIL" -gt 0 ]; then echo "test-run-lock: $PASS passed, $FAIL FAILED of $TOTAL" >&2; exit 1; fi
echo "test-run-lock: all $PASS passed"
