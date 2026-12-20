#!/usr/bin/env bash
# test-suite-admission.sh -- big tests/run-all.sh runs (more than 20 suites) take turns on a shared host: the
# host lock (tests/lib/run-lock.sh) is taken and released on pass, failure, INT and TERM; a
# second run waits; a run of 20 suites or fewer starts at once (the other cases set KIT_SUITE_LOCK_MIN=2); a loaded host does not hold a run back; high swap does,
# and a timeout exits 75; KIT_SUITE_LOCK=off and CI skip it. Negative control: with the lock off, two
# parallel runs overlap; with it on, they serialize. Tiny stub suites in a fixture kit, never the real suites.
# modules under test: tests/run-all.sh tests/lib/run-lock.sh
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
export KIT_SUITE_SWAPUSAGE='total = 0.00M  used = 0.00M  free = 0.00M'  # a swapping host cannot change a result
HIGH_SWAP='total = 28672.00M  used = 27648.00M  free = 1024.00M'

mkkit() {  # $1 = dir: a kit-shaped tree with the REAL run-all.sh, run-lock.sh and load-warn.sh
  mkdir -p "$1/tests/lib" "$1/lib/host" "$1/bin"
  cp "$DIR/tests/run-all.sh" "$1/tests/run-all.sh"
  cp "$DIR/tests/lib/run-lock.sh" "$DIR/tests/lib/job-count.sh" "$DIR/tests/lib/suites.sh" "$DIR/tests/lib/timeout.sh" "$1/tests/lib/"
  cp "$DIR/lib/host/load-warn.sh" "$1/lib/host/"
}
# stub_suite <kit> <name> <seconds> <rc>: logs start, whether the host lock exists, end. Before it sleeps it
# can wait for an event, so a case never rests on how fast a second run starts: SA_MEET=<n> until n runs have
# started this suite, SA_GATE=<file> until that file shows a waiting run. The 60 s cap only stops a hang.
stub_suite() {
  cat >"$1/tests/test-$2.sh" <<EOF
#!/usr/bin/env bash
echo "start $2 lock=\$([ -f "\$SA_LOCK/info" ] && echo present || echo absent)" >>"\$SA_LOG"
n=0
while [ "\$n" -lt 600 ]; do
  if [ "\$(grep -c "^start $2 " "\$SA_LOG")" -ge "\${SA_MEET:-1}" ] && { [ -z "\${SA_GATE:-}" ] || grep -q 'waiting for test lock' "\$SA_GATE"; }; then break; fi
  sleep 0.1; n=\$((n + 1))
done
sleep $3
echo "end $2" >>"\$SA_LOG"
exit $4
EOF
}
K="$TMP/kit"; mkkit "$K"
stub_suite "$K" alpha 2 0
stub_suite "$K" beta 2 0

# ra <env assignments...> -- <run-all args...>: a clean env, a private lock path, healthy swap, fast polls.
ra() {
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
  shift
  env -u CI -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD \
    KIT_RUN_ALL=1 RUN_ALL_JOBS=4 KIT_SUITE_LOCK="$LOCK" KIT_TEST_LOCK_POLL=1 KIT_SUITE_GATE_POLL=1 KIT_SUITE_LOCK_MIN=2 \
    SA_LOG="$LOG" SA_LOCK="$LOCK" ${envs[@]+"${envs[@]}"} \
    perl -e '$SIG{$_} = "DEFAULT" for qw(INT TERM HUP); exec @ARGV' bash "$K/tests/run-all.sh" "$@" # a nohup or launchd parent ignores HUP
}
wait_for() {  # wait_for <test command...>: poll until it succeeds; the 60 s cap only stops a hang
  local n=600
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

echo "[4] INT, TERM and HUP to the run (whole process group, as Ctrl-C does) release the lock, in a suite run and in the swap wait"
set -m
for sig in INT TERM HUP; do
  : >"$LOG"
  stub_suite "$K" alpha 20 0; stub_suite "$K" beta 20 0
  ra -- --all >/dev/null 2>&1 &
  RP=$!
  if wait_for lock_present && wait_for log_has 'start beta'; then
    kill -"$sig" -- "-$RP" 2>/dev/null
    wait "$RP" 2>/dev/null; RC=$?
    if [ "$RC" -ne 0 ] && [ ! -d "$LOCK" ]; then ok "SIG$sig: run ended (rc=$RC), lock released"; else no "SIG$sig rc=$RC lock=$([ -d "$LOCK" ] && echo present || echo gone)"; fi
  else
    kill -KILL -- "-$RP" 2>/dev/null; wait "$RP" 2>/dev/null
    no "SIG$sig: run never reached its suites (log=$(cat "$LOG"))"
  fi
  rm -rf "$LOCK"
done
for sig in INT TERM HUP; do
  : >"$LOG"; : >"$TMP/o1"
  ra KIT_SUITE_SWAPUSAGE="$HIGH_SWAP" KIT_TEST_LOCK_WAIT=60 KIT_SUITE_GATE_POLL=10 -- --all >"$TMP/o1" 2>&1 &
  RP=$!
  wait_for grep -q 'waiting on swap' "$TMP/o1"
  # Signal once the run is inside its sleep: bash can drop an INT that lands as it forks the child.
  wait_for pgrep -g "$RP" -x sleep >/dev/null
  kill -"$sig" -- "-$RP" 2>/dev/null
  wait "$RP" 2>/dev/null; RC=$?
  if [ "$RC" -ne 0 ] && [ "$RC" -ne 75 ] && [ ! -e "$LOCK" ] && [ ! -s "$LOG" ]; then ok "SIG$sig during the swap wait: run ended (rc=$RC), lock released"; else no "SIG$sig swap wait rc=$RC lock=$([ -e "$LOCK" ] && echo present || echo gone) o1=$(cat "$TMP/o1")"; fi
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
ra RUN_ALL_JOBS=1 KIT_SUITE_LOCK=off SA_MEET=2 -- --all >"$TMP/o1" 2>&1 &
P1=$!
ra RUN_ALL_JOBS=1 KIT_SUITE_LOCK=off SA_MEET=2 -- --all >"$TMP/o2" 2>&1 &
P2=$!
wait "$P1"; R1=$?; wait "$P2"; R2=$?
if [ "$R1" -eq 0 ] && [ "$R2" -eq 0 ] && overlapped; then ok "lock off: suites of the two runs ran at the same time ($(tr '\n' ',' <"$LOG" | sed 's/ lock=[a-z]*//g'))"
else no "lock off did not overlap (the control is void): $R1/$R2 log=$(cat "$LOG")"; fi

echo "[7] two parallel runs SERIALIZE with the lock on, and the second says who it waits for"
: >"$LOG"; : >"$TMP/o2"
ra RUN_ALL_JOBS=1 SA_GATE="$TMP/o2" -- --all >"$TMP/o1" 2>&1 &
P1=$!
wait_for lock_present
ra RUN_ALL_JOBS=1 -- --all >"$TMP/o2" 2>&1 &
P2=$!
wait "$P1"; R1=$?; wait "$P2"; R2=$?
if [ "$R1" -eq 0 ] && [ "$R2" -eq 0 ] && ! overlapped && [ "$(grep -c '^start' "$LOG")" = 4 ] \
   && grep -q 'waiting for test lock held by pid' "$TMP/o2"; then ok "no overlap, 4 suite starts, the waiter named the holder"
else no "$R1/$R2 overlapped=$(overlapped && echo yes || echo no) log=$(cat "$LOG") o2=$(cat "$TMP/o2")"; fi
[ ! -d "$LOCK" ] && ok "the lock is gone after both" || no "lock left behind"

echo "[8] a loaded host (load 99) does not hold a run back"
: >"$LOG"
OUT="$(ra KIT_LOAD_STUB=99 KIT_TEST_LOCK_WAIT=1 -- --all 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$(grep -c '^start' "$LOG")" = 2 ] && ! grep -q 'waiting' <<<"$OUT"; then ok "both suites ran at once, no wait line"; else no "rc=$RC log=$(cat "$LOG") out=$OUT"; fi

echo "[9] swap stays high: exit 75, no suite ran, the lock is released"
: >"$LOG"
OUT="$(ra KIT_SUITE_SWAPUSAGE="$HIGH_SWAP" KIT_TEST_LOCK_WAIT=2 -- --all 2>&1)"; RC=$?
if [ "$RC" -eq 75 ] && [ ! -s "$LOG" ] && [ ! -d "$LOCK" ] && grep -q 'gave up after 2s waiting on swap: 27.00 GB of swap in use, limit 16 GB' <<<"$OUT"; then ok "exit 75, nothing ran, lock released, used swap and limit named"
else no "rc=$RC log=$(cat "$LOG") out=$OUT"; fi
OUT="$(ra KIT_SUITE_SWAPUSAGE="$HIGH_SWAP" -- --list 2>&1)"; RC=$?
[ "$RC" -eq 0 ] && ok "--list ignores high swap and takes no lock" || no "--list rc=$RC out=$OUT"

echo "[10] opt-outs: KIT_SUITE_LOCK=off and CI skip the lock and the gate"
mkdir "$LOCK"; printf '%s\nother run\n2026-01-01 00:00:00\n' "$$" >"$LOCK/info"
: >"$LOG"
OUT="$(ra KIT_SUITE_LOCK=off KIT_SUITE_SWAPUSAGE="$HIGH_SWAP" KIT_TEST_LOCK_WAIT=2 -- --all 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$(grep -c '^start' "$LOG")" = 2 ]; then ok "KIT_SUITE_LOCK=off ran with high swap beside a held lock"; else no "rc=$RC out=$OUT"; fi
rm -rf "$LOCK"
H="$TMP/home"; mkdir -p "$H/.local/state/mini-suite.lock"; printf '%s\nother run\n2026-01-01 00:00:00\n' "$$" >"$H/.local/state/mini-suite.lock/info"
: >"$LOG"
OUT="$(env -u KIT_SUITE_LOCK -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD HOME="$H" CI=true KIT_SUITE_LOCK_MIN=2 RUN_ALL_JOBS=4 KIT_SUITE_SWAPUSAGE="$HIGH_SWAP" KIT_TEST_LOCK_WAIT=2 SA_LOG="$LOG" SA_LOCK="$H/.local/state/mini-suite.lock" bash "$K/tests/run-all.sh" --all 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$(grep -c '^start' "$LOG")" = 2 ] && ! grep -q 'waiting' <<<"$OUT"; then ok "CI=true ran with high swap beside a held default lock"; else no "rc=$RC out=$OUT"; fi
: >"$LOG"
OUT="$(env -u KIT_SUITE_LOCK -u KIT_TEST_LOCK -u KIT_TEST_LOCK_HELD -u CI HOME="$H" KIT_RUN_ALL=1 KIT_SUITE_LOCK_MIN=2 RUN_ALL_JOBS=4 KIT_TEST_LOCK_WAIT=1 SA_LOG="$LOG" SA_LOCK="$H/.local/state/mini-suite.lock" bash "$K/tests/run-all.sh" --all 2>&1)"; RC=$?
if [ "$RC" -eq 75 ] && [ ! -s "$LOG" ]; then ok "without CI the same default lock holds the run back (exit 75)"; else no "rc=$RC out=$OUT"; fi
rm -rf "$H"

echo "[11] only big runs take turns: 20 suites start beside a live holder, 21 wait (default minimum)"
B="$TMP/big"; mkkit "$B"
for n in $(seq 1 20); do stub_suite "$B" "s$n" 0 0; done
big() { K="$B" ra KIT_SUITE_LOCK_MIN= KIT_TEST_LOCK_WAIT=1 "$@" -- --all 2>&1; }
mkdir "$LOCK"; printf '%s\nother run\n2026-01-01 00:00:00\n' "$$" >"$LOCK/info"
: >"$LOG"; OUT="$(big)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$(grep -c '^start' "$LOG")" = 20 ] && ! grep -q 'waiting' <<<"$OUT"; then ok "20 suites start at once beside a live holder"; else no "20: rc=$RC starts=$(grep -c '^start' "$LOG") out=$(grep -v ' ok$' <<<"$OUT" | head -5)"; fi
: >"$LOG"; OUT="$(big KIT_SUITE_SWAPUSAGE="$HIGH_SWAP")"; RC=$?
if [ "$RC" -eq 0 ] && ! grep -q 'waiting' <<<"$OUT"; then ok "20 suites do not check swap"; else no "20 high swap: rc=$RC"; fi
: >"$LOG"; OUT="$(big KIT_SUITE_LOCK_MIN=many)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$(grep -c 'KIT_SUITE_LOCK_MIN=many is not a usable number, using 21' <<<"$OUT")" = 1 ]; then ok "a bad minimum warns once and uses 21"; else no "bad minimum: rc=$RC out=$(head -3 <<<"$OUT")"; fi
stub_suite "$B" s21 0 0
: >"$LOG"; OUT="$(big)"; RC=$?
if [ "$RC" -eq 75 ] && [ ! -s "$LOG" ] && grep -q 'waiting for test lock held by pid .*big test runs (more than 20 suites) take turns' <<<"$OUT"; then ok "21 suites wait, say why, and give up with 75"; else no "21: rc=$RC starts=$(grep -c '^start' "$LOG") out=$(head -5 <<<"$OUT")"; fi
rm -rf "$LOCK"

echo
if [ "$fail" -gt 0 ]; then echo "test-suite-admission: $pass passed, $fail FAILED" >&2; exit 1; fi
echo "test-suite-admission: all $pass passed"
