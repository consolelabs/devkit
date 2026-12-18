#!/usr/bin/env bash
# test-suite-admission.sh -- tests/run-all.sh and bin/test-affected wait their turn on a shared host:
# the host lock (tests/lib/run-lock.sh) is taken for a multi-suite run and released on pass, failure, INT
# and TERM; a second run waits; a one-suite run takes no lock; a busy host (load) holds the run back and a
# timeout exits 75; KIT_SUITE_LOCK=off and CI skip it. Negative control: with the lock off, two parallel
# runs overlap; with it on, they serialize. Tiny stub suites in a fixture kit, never the real suites.
# modules under test: tests/run-all.sh bin/test-affected tests/lib/run-lock.sh
set -uo pipefail
export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-no-operator.$$"
DIR="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
ok() { echo "  ok: $*"; pass=$((pass+1)); }
no() { echo "  FAIL: $*" >&2; fail=$((fail+1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
LOCK="$TMP/host.lock"
LOG="$TMP/suites.log"

mkkit() {  # $1 = dir: a kit-shaped tree with the REAL run-all.sh, run-lock.sh and load-warn.sh
  mkdir -p "$1/tests/lib" "$1/lib/host" "$1/bin"
  cp "$DIR/tests/run-all.sh" "$1/tests/run-all.sh"
  cp "$DIR/tests/lib/run-lock.sh" "$DIR/tests/lib/job-count.sh" "$DIR/tests/lib/suites.sh" "$DIR/tests/lib/timeout.sh" "$1/tests/lib/"
  cp "$DIR/lib/host/load-warn.sh" "$1/lib/host/"
}
# stub_suite <kit> <name> <seconds> <rc>: logs start, whether the host lock exists, end.
stub_suite() {
  cat >"$1/tests/test-$2.sh" <<EOF
#!/usr/bin/env bash
echo "start $2 lock=\$([ -f "\$SA_LOCK/info" ] && echo present || echo absent)" >>"\$SA_LOG"
sleep $3
echo "end $2" >>"\$SA_LOG"
exit $4
EOF
}
K="$TMP/kit"; mkkit "$K"
stub_suite "$K" alpha 2 0
stub_suite "$K" beta 2 0

# ra <env assignments...> -- <run-all args...>: a clean env, a private lock path, a quiet host, fast polls.
ra() {
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
  shift
  env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD -u KIT_LOAD_STUB_FILE -u KIT_SUITE_SWAPUSAGE \
    KIT_RUN_ALL=1 RUN_ALL_JOBS=4 KIT_SUITE_LOCK="$LOCK" KIT_TEST_LOCK_POLL=1 KIT_SUITE_GATE_POLL=1 KIT_LOAD_STUB=0 \
    SA_LOG="$LOG" SA_LOCK="$LOCK" ${envs[@]+"${envs[@]}"} bash "$K/tests/run-all.sh" "$@"
}
wait_for() {  # wait_for <secs> <test command...>
  local n=$(($1 * 10)); shift
  while [ "$n" -gt 0 ]; do "$@" && return 0; sleep 0.1; n=$((n - 1)); done
  return 1
}
lock_present() { [ -f "$LOCK/info" ]; }
log_has() { grep -q "$1" "$LOG" 2>/dev/null; }
# overlapped: 0 when the log shows a suite starting before another has ended.
overlapped() { awk '/^start /{ if (open > 0) o = 1; open++ } /^end /{ open-- } END { exit !o }' "$LOG"; }

echo "[1] the lock is held while a multi-suite run works, then released"
: >"$LOG"
OUT="$(ra -- --all 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$(grep -c 'lock=present' "$LOG")" = 2 ] && [ ! -d "$LOCK" ]; then ok "both suites saw the lock; it is gone after the run"
else no "rc=$RC log=$(cat "$LOG") lock=$([ -d "$LOCK" ] && echo present || echo gone) out=$OUT"; fi

echo "[2] a failing suite still releases the lock, and the exit code is the suites' verdict"
stub_suite "$K" beta 1 1
: >"$LOG"
OUT="$(ra -- --all 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && [ ! -d "$LOCK" ]; then ok "exit 1 and the lock is released"; else no "rc=$RC lock=$([ -d "$LOCK" ] && echo present || echo gone) out=$OUT"; fi
stub_suite "$K" beta 2 0

echo "[3] a one-suite run takes no lock"
: >"$LOG"
OUT="$(ra -- --only alpha 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && grep -q '^run-all: 1 suites' <<<"$OUT" && grep -q 'start alpha lock=absent' "$LOG"; then ok "--only a single suite: lock absent while it ran"
else no "rc=$RC log=$(cat "$LOG") out=$OUT"; fi
OUT="$(ra -- --only alpha 2>&1)"
mkdir "$LOCK"; printf '%s\nother run\n2026-01-01 00:00:00\n' "$$" >"$LOCK/info"
: >"$LOG"
OUT="$(ra KIT_TEST_LOCK_WAIT=2 -- --only alpha 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && grep -q 'start alpha' "$LOG" && ! grep -q 'waiting' <<<"$OUT"; then ok "a one-suite run goes ahead while another run holds the lock"
else no "rc=$RC out=$OUT"; fi
rm -rf "$LOCK"

echo "[4] SIGINT and SIGTERM to the run (whole process group, as Ctrl-C does) release the lock"
set -m
for sig in INT TERM; do
  : >"$LOG"
  stub_suite "$K" alpha 20 0; stub_suite "$K" beta 20 0
  ra -- --all >/dev/null 2>&1 &
  RP=$!
  if wait_for 15 lock_present && wait_for 15 log_has 'start beta'; then
    kill -"$sig" -- "-$RP" 2>/dev/null
    wait "$RP" 2>/dev/null; RC=$?
    if [ "$RC" -ne 0 ] && [ ! -d "$LOCK" ]; then ok "SIG$sig: run ended (rc=$RC), lock released"; else no "SIG$sig rc=$RC lock=$([ -d "$LOCK" ] && echo present || echo gone)"; fi
  else
    kill -KILL -- "-$RP" 2>/dev/null; wait "$RP" 2>/dev/null
    no "SIG$sig: run never reached its suites (log=$(cat "$LOG"))"
  fi
  rm -rf "$LOCK"
done
set +m
stub_suite "$K" alpha 2 0; stub_suite "$K" beta 2 0

echo "[5] a stale lock (dead pid) is reclaimed and the run goes ahead"
DEAD="$(bash -c 'echo $$')"
mkdir "$LOCK"; printf '%s\nold run\n2026-01-01 00:00:00\n' "$DEAD" >"$LOCK/info"
: >"$LOG"
OUT="$(ra KIT_TEST_LOCK_WAIT=10 -- --all 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && grep -q "reclaimed a stale lock, holder pid $DEAD is gone" <<<"$OUT" && [ "$(grep -c 'lock=present' "$LOG")" = 2 ] && [ ! -d "$LOCK" ]; then ok "reclaimed with one log line, ran, released"
else no "rc=$RC out=$OUT log=$(cat "$LOG")"; fi

echo "[6] NEGATIVE CONTROL: two parallel runs OVERLAP with the lock off (one suite at a time per run, so any overlap is between the runs)"
: >"$LOG"
ra RUN_ALL_JOBS=1 KIT_SUITE_LOCK=off -- --all >"$TMP/o1" 2>&1 &
P1=$!
ra RUN_ALL_JOBS=1 KIT_SUITE_LOCK=off -- --all >"$TMP/o2" 2>&1 &
P2=$!
wait "$P1"; R1=$?; wait "$P2"; R2=$?
if [ "$R1" -eq 0 ] && [ "$R2" -eq 0 ] && overlapped; then ok "lock off: suites of the two runs ran at the same time ($(tr '\n' ',' <"$LOG" | sed 's/ lock=[a-z]*//g'))"
else no "lock off did not overlap (the control is void): $R1/$R2 log=$(cat "$LOG")"; fi

echo "[7] two parallel runs SERIALIZE with the lock on, and the second says who it waits for"
: >"$LOG"
ra RUN_ALL_JOBS=1 -- --all >"$TMP/o1" 2>&1 &
P1=$!
wait_for 15 lock_present
ra RUN_ALL_JOBS=1 -- --all >"$TMP/o2" 2>&1 &
P2=$!
wait "$P1"; R1=$?; wait "$P2"; R2=$?
if [ "$R1" -eq 0 ] && [ "$R2" -eq 0 ] && ! overlapped && [ "$(grep -c '^start' "$LOG")" = 4 ] \
   && grep -q 'waiting for test lock held by pid' "$TMP/o2"; then ok "no overlap, 4 suite starts, the waiter named the holder"
else no "$R1/$R2 overlapped=$(overlapped && echo yes || echo no) log=$(cat "$LOG") o2=$(cat "$TMP/o2")"; fi
[ ! -d "$LOCK" ] && ok "the lock is gone after both" || no "lock left behind"

echo "[8] a busy host (load 45) holds the run back until the load falls"
LF="$TMP/load"; echo 45 >"$LF"
: >"$LOG"
ra KIT_LOAD_STUB_FILE="$LF" -- --all >"$TMP/o1" 2>&1 &
P1=$!
wait_for 10 grep -q 'calm down' "$TMP/o1"
SLEPT="$(cat "$LOG")"
echo 5 >"$LF"
wait "$P1"; R1=$?
if [ "$R1" -eq 0 ] && [ -z "$SLEPT" ] && grep -q 'waiting for the host to calm down: 1-min load 45 is 30 or more' "$TMP/o1" && [ "$(grep -c '^start' "$LOG")" = 2 ]; then ok "no suite started at load 45; both ran once it fell to 5"
else no "rc=$R1 before-drop-log=[$SLEPT] o1=$(cat "$TMP/o1")"; fi

echo "[9] load that never falls: exit 75, no suite ran, the lock is released"
echo 45 >"$LF"; : >"$LOG"
OUT="$(ra KIT_LOAD_STUB_FILE="$LF" KIT_TEST_LOCK_WAIT=2 -- --all 2>&1)"; RC=$?
if [ "$RC" -eq 75 ] && [ ! -s "$LOG" ] && [ ! -d "$LOCK" ] && grep -q 'gave up after' <<<"$OUT"; then ok "exit 75, nothing ran, lock released"
else no "rc=$RC log=$(cat "$LOG") out=$OUT"; fi
OUT="$(ra KIT_LOAD_STUB_FILE="$LF" -- --list 2>&1)"; RC=$?
[ "$RC" -eq 0 ] && ok "--list ignores the busy host and takes no lock" || no "--list rc=$RC out=$OUT"

echo "[10] opt-outs: KIT_SUITE_LOCK=off and CI skip the lock and the gate"
mkdir "$LOCK"; printf '%s\nother run\n2026-01-01 00:00:00\n' "$$" >"$LOCK/info"
: >"$LOG"
OUT="$(ra KIT_SUITE_LOCK=off KIT_LOAD_STUB_FILE="$LF" KIT_TEST_LOCK_WAIT=2 -- --all 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$(grep -c '^start' "$LOG")" = 2 ]; then ok "KIT_SUITE_LOCK=off ran at load 45 beside a held lock"; else no "rc=$RC out=$OUT"; fi
rm -rf "$LOCK"
H="$TMP/home"; mkdir -p "$H/.local/state/mini-suite.lock"; printf '%s\nother run\n2026-01-01 00:00:00\n' "$$" >"$H/.local/state/mini-suite.lock/info"
: >"$LOG"
OUT="$(env -u KIT_SUITE_LOCK -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD HOME="$H" CI=true RUN_ALL_JOBS=4 KIT_LOAD_STUB_FILE="$LF" KIT_TEST_LOCK_WAIT=2 SA_LOG="$LOG" SA_LOCK="$H/.local/state/mini-suite.lock" bash "$K/tests/run-all.sh" --all 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$(grep -c '^start' "$LOG")" = 2 ] && ! grep -q 'waiting' <<<"$OUT"; then ok "CI=true ran at load 45 beside a held default lock"; else no "rc=$RC out=$OUT"; fi
: >"$LOG"
OUT="$(env -u KIT_SUITE_LOCK -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD -u CI HOME="$H" KIT_RUN_ALL=1 RUN_ALL_JOBS=4 KIT_LOAD_STUB=0 KIT_TEST_LOCK_WAIT=1 SA_LOG="$LOG" SA_LOCK="$H/.local/state/mini-suite.lock" bash "$K/tests/run-all.sh" --all 2>&1)"; RC=$?
if [ "$RC" -eq 75 ] && [ ! -s "$LOG" ]; then ok "without CI the same default lock holds the run back (exit 75)"; else no "rc=$RC out=$OUT"; fi
rm -rf "$H"

echo "[11] bin/test-affected takes the same lock for a multi-suite run"
F="$TMP/ta"; mkdir -p "$F/bin" "$F/lib/host" "$F/tests/lib" "$F/lib/thing"
cp "$DIR/bin/test-affected" "$F/bin/test-affected"; cp "$DIR/lib/host/load-warn.sh" "$F/lib/host/"
cp "$DIR/tests/lib/run-lock.sh" "$DIR/tests/lib/job-count.sh" "$DIR/tests/lib/suites.sh" "$DIR/tests/lib/timeout.sh" "$DIR/tests/lib/test-cache.sh" "$F/tests/lib/"
echo 'echo one' >"$F/lib/thing/engine.sh"
for n in one two; do
  cat >"$F/tests/test-$n.sh" <<EOF
#!/usr/bin/env bash
# names lib/thing/engine.sh
echo lib/thing/engine.sh >/dev/null
echo "start $n lock=\$([ -f "\$SA_LOCK/info" ] && echo present || echo absent)" >>"\$SA_LOG"
exit 0
EOF
done
git -C "$F" init -q . 2>/dev/null && git -C "$F" add -A && git -C "$F" -c user.name=t -c user.email=t@example.com commit -q -m base
echo 'echo two' >"$F/lib/thing/engine.sh"
ta() { ( cd "$F" && env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD KIT_SUITE_LOCK="$LOCK" KIT_TEST_LOCK_POLL=1 KIT_LOAD_STUB=0 SA_LOG="$LOG" SA_LOCK="$LOCK" "$@" bash bin/test-affected --base HEAD --no-cache 2>&1 ); }
: >"$LOG"
OUT="$(ta)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$(grep -c 'lock=present' "$LOG")" = 2 ] && [ ! -d "$LOCK" ]; then ok "two suites: both saw the lock, released after"; else no "rc=$RC log=$(cat "$LOG") out=$OUT"; fi
mkdir "$LOCK"; printf '%s\nother run\n2026-01-01 00:00:00\n' "$$" >"$LOCK/info"
: >"$LOG"
OUT="$(ta KIT_TEST_LOCK_WAIT=1)"; RC=$?
if [ "$RC" -eq 75 ] && [ ! -s "$LOG" ] && grep -q 'gave up after' <<<"$OUT"; then ok "held lock: waits, gives up with 75, runs nothing"; else no "rc=$RC log=$(cat "$LOG") out=$OUT"; fi
rm -rf "$LOCK"
rm -f "$F/tests/test-two.sh"; git -C "$F" add -A; git -C "$F" -c user.name=t -c user.email=t@example.com commit -q -m drop
echo 'echo three' >"$F/lib/thing/engine.sh"
mkdir "$LOCK"; printf '%s\nother run\n2026-01-01 00:00:00\n' "$$" >"$LOCK/info"
: >"$LOG"
OUT="$(ta KIT_TEST_LOCK_WAIT=1)"; RC=$?
if [ "$RC" -eq 0 ] && grep -q 'start one' "$LOG"; then ok "one suite: no lock taken, ran beside a held lock"; else no "rc=$RC log=$(cat "$LOG") out=$OUT"; fi
rm -rf "$LOCK"

echo
if [ "$fail" -gt 0 ]; then echo "test-suite-admission: $pass passed, $fail FAILED" >&2; exit 1; fi
echo "test-suite-admission: all $pass passed"
