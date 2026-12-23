#!/usr/bin/env bash
# test-lock-atomic-create.sh -- every directory lock refuses a second owner even when mkdir(1) lies.
# A fake mkdir first on PATH exits 0 when the directory already exists. That is what the uutils (Rust) mkdir
# does for the loser of a race, made to happen every time, so this fails on any OS if a lock trusts mkdir(1).
# modules under test: lib/host/atomic-mkdir.sh tests/lib/run-lock.sh tests/lib/host-slots.sh lib/mega/mega.sh
#   lib/queue/orchestrate.sh lib/queue/orca-backend.sh lib/skill-curator/lib/common.sh lib/wrap/wrap-common.sh
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-no-operator.$$"
chk() { if [ "$2" = "$3" ]; then echo "  PASS $1"; else echo "  FAIL $1 (want '$2', got '$3')"; fi; }

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/dk-lock-create.XXXXXX")" || exit 1
trap 'rm -rf "$TMPD"' EXIT
REAL_MKDIR="$(command -v mkdir)"
mkdir "$TMPD/bin" "$TMPD/noperl"
cat >"$TMPD/bin/mkdir" <<EOF2
#!/bin/sh
"$REAL_MKDIR" "\$@" 2>/dev/null && exit 0
for d; do :; done
[ -d "\$d" ]
EOF2
chmod +x "$TMPD/bin/mkdir"
git init -q "$TMPD/repo"

# lock_code <name>: shell code that tries the lock once and exits 0 only as its owner. $K = kit, $W = work dir.
lock_code() {
  case "$1" in
    run-lock)      echo '. "$K/tests/lib/run-lock.sh"; echo TRY; run_lock_acquire' ;;
    host-slots)    echo '. "$K/tests/lib/host-slots.sh"; echo TRY; host_slot_acquire' ;;
    mega)          echo '. "$K/lib/mega/mega.sh"; echo TRY; _tick_lock "$W"' ;;
    orchestrate)   echo '. "$K/lib/queue/orchestrate.sh"; echo TRY; _lock "$W/flip.lock"' ;;
    orca)          echo '. "$K/lib/queue/orchestrate.sh"; . "$K/lib/queue/orca-backend.sh"; echo TRY; _orca_lock_take "$W"' ;;
    skill-curator) echo '. "$K/lib/skill-curator/lib/common.sh"; echo TRY; si_acquire_lock' ;;
    wrap)          echo '. "$K/lib/wrap/wrap-common.sh"; . "$K/lib/wrap/wrap-sweep.sh"; echo TRY; _wrap_repo_lock_acquire "$W/../repo" 1' ;;
  esac
}
# RIVAL: another live process takes the lock right after a stale one is moved away, before the new create.
# shellcheck disable=SC2016  # expanded in the child shell
RIVAL='rival() { : >"$W/rival-ran"; "$REAL_MKDIR" "$1" && echo "$LIVE" >"$1/$PIDFILE"; }
rmdir() { command rmdir "$@" && rival "$1"; }
mv() { command mv "$@" || return 1; case "$1" in */pid) ;; *) rival "$1" ;; esac; }
'
# lock_env <command...>: private paths, short waits, the fake mkdir, and an alarm for the locks that wait forever.
lock_env() {
  env -u CI -u KIT_TEST_LOCK_HELD -u KIT_TEST_HOST_SLOT_HELD PATH="$TMPD/bin:$PATH" K="$KIT" W="$W" \
    REAL_MKDIR="$REAL_MKDIR" LIVE="$$" PIDFILE="$PIDFILE" KIT_SUITE_LOCK="$W/run.lock" KIT_TEST_LOCK_WAIT=1 \
    KIT_TEST_LOCK_POLL=1 KIT_SUITE_SWAPUSAGE='used = 0.00M' KIT_TEST_HOST_SLOTS=1 KIT_TEST_SLOT_DIR="$W/slots" \
    MEGA_TICK_LOCK_WAIT_SECS=0.4 FLIP_LOCK_POLL_SECS=0.1 XDG_STATE_HOME="$W/state" \
    SKILL_CURATOR_STATE_DIR="$W/curator" perl -e 'alarm shift; exec @ARGV' "$@"
}
# try <name> [<prelude>]: owned, refused, or never-tried when the lock file did not even load.
try() {
  local out
  out="$( { lock_env 6 bash -c "${2:-}$(lock_code "$1") && echo OWNED"; } 2>/dev/null )"
  case "$out" in *OWNED*) echo owned ;; *TRY*) echo refused ;; *) echo never-tried ;; esac
}

check_lock() { # check_lock <name>
  local name="$1" W="$TMPD/$1" PIDFILE=pid holder n=150
  mkdir "$W"; [ "$name" != run-lock ] || PIDFILE=info
  # The first owner becomes a sleep with the same pid, so the lock stays and its pid is alive.
  lock_env 60 bash -c "$(lock_code "$name") && echo OWNED \$\$ && exec sleep 50" >"$W/first" 2>&1 &
  holder=$!
  while ! grep -q OWNED "$W/first" && [ "$n" -gt 0 ]; do sleep 0.1; n=$((n - 1)); done
  chk "$name: the first owner gets the free lock" 1 "$(grep -c OWNED "$W/first")"
  chk "$name: a second owner is refused while the first is alive" refused "$(try "$name")"
  kill "$(sed -n 's/^OWNED //p' "$W/first")"; wait "$holder" 2>/dev/null
  chk "$name: refused when a rival takes the lock during the stale takeover" refused "$(try "$name" "$RIVAL")"
  chk "$name: that takeover did run" yes "$([ -e "$W/rival-ran" ] && echo yes || echo no)"
}

LOCKS="run-lock host-slots mega orchestrate orca skill-curator wrap"
# In parallel: a lock that waits forever costs its whole alarm, twice.
for name in $LOCKS; do check_lock "$name" >"$TMPD/$name.out" 2>/dev/null & done
wait
{
for name in $LOCKS; do cat "$TMPD/$name.out"; done
echo "=== the create itself, in both copies ==="
ln -s "$REAL_MKDIR" "$TMPD/noperl/mkdir"
for pair in "atomic_mkdir lib/host/atomic-mkdir.sh" "_rl_mkdir tests/lib/run-lock.sh"; do
  fn="${pair%% *}"; f="$KIT/${pair#* }"
  for p in "$PATH" "$TMPD/noperl"; do
    how=perl; [ "$p" = "$PATH" ] || how="no perl"
    d="$TMPD/$fn-${how% *}"
    # shellcheck disable=SC1090,SC2030,SC2031  # sourced by path; PATH is meant to change only in here
    got="$( . "$f"; PATH="$p"; umask 027; "$fn" "$d" && printf 'made '; "$fn" "$d" 2>/dev/null || printf 'refused' )"
    chk "$fn ($how): makes it once, then refuses" "made refused" "$got"
    # shellcheck disable=SC2012  # one known path
    chk "$fn ($how): permissions follow the umask" drwxr-x--- "$(ls -ld "$d" | cut -c1-10)"
  done
done
} | tee "$TMPD/all"

pass="$(grep -c '^  PASS' "$TMPD/all")"; fail="$(grep -c '^  FAIL' "$TMPD/all")"
echo
echo "lock-atomic-create: $pass passed, $fail failed"
[ "$fail" -eq 0 ] && [ "$pass" -eq 36 ] # 7 locks x 4, plus 2 copies x 2 x 2: a lock that printed nothing is a failure
