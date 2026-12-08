# Verification: concurrent check cache writes dropped entries

Observed on `consolelabs/devkit` `master` CI run `47962023395` (`f6d8d732`, `test (ubuntu-latest, shard 3/5)`): `test-wave5-ax-ledger.sh` failed with `FAIL 12 concurrent checks keep all 12 cache entries (got 10)`. A follow-up CI run (`47976182350`, `902ae92a`, `ubuntu-26.04`) failed both `12 concurrent checks` (`got 11`) and `6 concurrent writers reclaiming a dead lock` (`got 5`).

## Cause

Two distinct root causes in `_check_cache_put` (`lib/gate/gate-ledger.sh`):

1. **TOCTOU stale-lock theft (all platforms):** Waiter B read `holder` from `$lock/pid` of normal writer A, A exited normally and removed `$lock`, writer C acquired `$lock`, and B resumed at `! kill -0 "$holder"` (true for dead A) and ran `mv "$lock" "$lock.stale.$me"`, stealing C's live lock. Reproduced locally under 16 CPU burners (`got 11/12`, `DIAG STALE_RECLAIM me=45975 seen_holder=45937 actual_pid=46015`, `DIAG TRAP_MISMATCH me=46015 cur=46032`).
2. **Non-atomic `uutils mkdir 0.10.0` on Ubuntu 26.04 (`ubuntu-latest`):** GitHub `ubuntu-latest` runs Ubuntu 26.04 with Rust `uutils coreutils 0.10.0`. Under concurrent `mkdir "$lock"` races (without `-p`), `uutils mkdir 0.10.0` returned exit 0 to multiple simultaneous callers (2 to 5 simultaneous winners in 46 of 50 rounds of 8-way concurrent `mkdir`), allowing two writers to enter the critical section back-to-back with no stale reclaim (`ACQ me=744` immediately followed by `ACQ me=832`, then both rewriting `.gate-check.cache` concurrently; 5/15 failures in `ubuntu:26.04` container).

## Fix

- Replace external `mkdir` locking in `_check_cache_put` with shell builtin noclobber (`set -C; until printf '%s\n' "$me" > "$lock" 2>/dev/null; do ... done; set +C`), which calls kernel `open(O_WRONLY | O_CREAT | O_EXCL)` directly from bash without invoking `uutils mkdir` (0/50 multi-winner races in 8-way concurrent `ubuntu:26.04` test).
- Serialize stale-lock reclamation through `$file.lock.reclaim` (also `set -C` / `O_CREAT|O_EXCL`) and re-verify inside the reclaim gate that the lock still holds the dead `$holder` before moving `$lock` aside. Support both file locks (`$lock`) and legacy directory locks (`$lock/pid`).
- Guard the subshell `EXIT` trap with `lock_held` and ownership verification (`[ -z "$cur" ] || [ "$cur" = "$me" ]`) using a single atomic `rm -f "$lock"`, and clean `$reclaim` on exit if held (`reclaim_held=1`).
- Replace per-poll `cat`/`head` forks with bash `read` builtins, prefer `$BASHPID` with `exec sh -c 'echo $PPID'` fallback for Bash 3.2, and bound waiting to 4s per unchanged holder (wedged lock) with a 12s hard cap under live holder turnover (`stall_dl=$((SECONDS + 4))`, `max_dl=$((SECONDS + 12))`).
- Add a 6-way concurrent dead-lock reclaim test in `tests/test-wave5-ax-ledger.sh`.

## Green run

### macOS (Bash 3.2)

```
Command: /bin/bash tests/test-wave5-ax-ledger.sh
Exit: 0
Output:
  PASS 12 concurrent checks keep all 12 cache entries (got 12)
  PASS no lock or temp file is left beside the cache
  PASS a sourced check that writes the cache returns 0
  PASS a sourced check that writes the cache keeps the caller's EXIT trap
  PASS the sourced check did write its entry
  PASS a lock left by a dead writer is reclaimed
  PASS the reclaimed lock is gone afterwards
  PASS 6 concurrent writers reclaiming a dead lock keep all 6 entries (got 6)
  PASS no lock, reclaim gate, or temp file is left after concurrent reclaim
  wave5-ax-ledger: 138 passed, 0 failed
Verdict: PASS
```

Wedged-lock bound check (live holder PID owns either a file lock or a legacy directory lock; verify `check` exits 0 within <= 5s wall-clock and preserves the live lock):

```
Command:
  /bin/bash -c '
    GL="$(pwd)/lib/gate/gate-ledger.sh"
    TD="$(mktemp -d "${TMPDIR:-/tmp}/wedge-test.XXXXXX")"
    mkdir -p "$TD/nogit" "$TD/f/runs" "$TD/d/runs" "$TD/d/.gate-check.cache.lock"
    printf "2026-01-01T00:00:00Z | START | lane=tiny classified=tiny type=t ctype=t repo=r\n" > "$TD/f/runs/w1.log"
    printf "2026-01-01T00:00:00Z | START | lane=tiny classified=tiny type=t ctype=t repo=r\n" > "$TD/d/runs/w1.log"
    sleep 20 & HOLDER=$!; trap "kill $HOLDER 2>/dev/null || true" EXIT
    printf "%s\n" "$HOLDER" > "$TD/f/.gate-check.cache.lock"
    printf "%s\n" "$HOLDER" > "$TD/d/.gate-check.cache.lock/pid"
    sleep 2.2
    t0="$(date +%s)"; (cd "$TD/nogit" && DWARVES_KIT_LOG_DIR="$TD/f" /bin/bash "$GL" check tiny w1 >/dev/null 2>&1); rc_f=$?; el_f=$(( $(date +%s) - t0 )); ex_f=0; [ -f "$TD/f/.gate-check.cache.lock" ] && ex_f=1
    t0="$(date +%s)"; (cd "$TD/nogit" && DWARVES_KIT_LOG_DIR="$TD/d" /bin/bash "$GL" check tiny w1 >/dev/null 2>&1); rc_d=$?; el_d=$(( $(date +%s) - t0 )); ex_d=0; [ -d "$TD/d/.gate-check.cache.lock" ] && ex_d=1
    kill "$HOLDER" 2>/dev/null || true
    echo "wedged-file: rc=$rc_f elapsed=${el_f}s preserved=$ex_f"
    echo "wedged-dir:  rc=$rc_d elapsed=${el_d}s preserved=$ex_d"
    [ "$rc_f" -eq 0 ] && [ "$el_f" -le 5 ] && [ "$ex_f" -eq 1 ] && [ "$rc_d" -eq 0 ] && [ "$el_d" -le 5 ] && [ "$ex_d" -eq 1 ]
  '
Exit: 0
Output:
  wedged-file: rc=0 elapsed=4s preserved=1
  wedged-dir:  rc=0 elapsed=4s preserved=1
Verdict: PASS
```

### Linux (Ubuntu 26.04 with uutils 0.10.0 + Debian bookworm-slim with GNU bash 5.2)

30 consecutive rounds of BOTH 12-way concurrent checks AND 6-way concurrent dead-lock reclaim (alternating legacy dir dead locks and file dead locks) under 12 CPU burners in a 2-CPU container:

```
Command (run in both ubuntu:26.04 and debian:bookworm-slim via container run --rm -c 2 -m 1G -v "$PWD:/work:ro" <image> bash -c '...'):
  TD="$(mktemp -d /tmp/linux-verify.XXXXXX)"; trap 'rm -rf "$TD"' EXIT; NOGIT="$TD/nogit"; mkdir -p "$NOGIT"
  for r in $(seq 1 30); do
    mkdir -p "$TD/c12_$r/runs" "$TD/sr6_$r/runs"
    for i in $(seq 1 12); do printf '2026-01-01T00:00:00Z | START | lane=tiny classified=tiny type=t ctype=t repo=r\n' > "$TD/c12_$r/runs/c$i.log"; done
    for i in $(seq 1 6); do printf '2026-01-01T00:00:00Z | START | lane=tiny classified=tiny type=t ctype=t repo=r\n' > "$TD/sr6_$r/runs/sr$i.log"; done
  done
  sleep 2.5
  BURNERS=""; for b in $(seq 1 12); do ( while :; do :; done ) & BURNERS="$BURNERS $!"; done
  trap 'kill $BURNERS 2>/dev/null || true; rm -rf "$TD"' EXIT
  p12=0; f12=0; p6=0; f6=0
  for r in $(seq 1 30); do
    CLOG="$TD/c12_$r"; PIDS=""
    for i in $(seq 1 12); do (cd "$NOGIT" && DWARVES_KIT_LOG_DIR="$CLOG" bash /work/lib/gate/gate-ledger.sh check tiny "c$i" >/dev/null 2>&1) & PIDS="$PIDS $!"; done
    for p in $PIDS; do wait "$p"; done
    n="$(tail -n +2 "$CLOG/.gate-check.cache" 2>/dev/null | grep -c . || true)"; left=0; for f in "$CLOG"/.gate-check.cache.*; do [ -e "$f" ] && left=1; done
    if [ "$n" -eq 12 ] && [ "$left" -eq 0 ]; then p12=$((p12 + 1)); else f12=$((f12 + 1)); fi
    SLOG="$TD/sr6_$r"
    if [ $((r % 2)) -eq 1 ]; then mkdir -p "$SLOG/.gate-check.cache.lock"; printf '999999\n' > "$SLOG/.gate-check.cache.lock/pid"; else printf '999999\n' > "$SLOG/.gate-check.cache.lock"; fi
    PIDS=""
    for i in $(seq 1 6); do (cd "$NOGIT" && DWARVES_KIT_LOG_DIR="$SLOG" bash /work/lib/gate/gate-ledger.sh check tiny "sr$i" >/dev/null 2>&1) & PIDS="$PIDS $!"; done
    for p in $PIDS; do wait "$p"; done
    n6="$(tail -n +2 "$SLOG/.gate-check.cache" 2>/dev/null | grep -c . || true)"; left6=0; for f in "$SLOG"/.gate-check.cache.*; do [ -e "$f" ] && left6=1; done
    if [ "$n6" -eq 6 ] && [ "$left6" -eq 0 ]; then p6=$((p6 + 1)); else f6=$((f6 + 1)); fi
  done
  kill $BURNERS 2>/dev/null || true
  echo "LINUX 30-ROUND STRESS (12 burners): 12-way=$p12/30 PASS ($f12 FAIL), 6-way-reclaim=$p6/30 PASS ($f6 FAIL)"
  [ "$f12" -eq 0 ] && [ "$f6" -eq 0 ]
Exit: 0 (both images)
Output (ubuntu:26.04, GNU bash 5.3.9, uutils coreutils 0.10.0):
  LINUX 30-ROUND STRESS (12 burners): 12-way=30/30 PASS (0 FAIL), 6-way-reclaim=30/30 PASS (0 FAIL)
Output (debian:bookworm-slim, GNU bash 5.2.15, GNU coreutils 9.1):
  LINUX 30-ROUND STRESS (12 burners): 12-way=30/30 PASS (0 FAIL), 6-way-reclaim=30/30 PASS (0 FAIL)
Verdict: PASS
```

Additional checks (all exit 0):
- `bash tests/test-bash32-parse.sh`: `PASS under /bin/bash (3.2) (275 shipped shell files parsed)`
- `shellcheck -S warning lib/gate/gate-ledger.sh tests/test-wave5-ax-ledger.sh`: 0 warnings
- `bash tests/run-all.sh --changed --time`: `all 85 suites passed, 0 skipped for missing tooling`
- `bash scripts/check.sh`: `pr-shape: 0 failed`, `check: all clear` (971/971 meta tests, owners, secret scan, gardener checks)

## Negative control

1. Direct `uutils mkdir 0.10.0` atomicity probe in `ubuntu:26.04` (8 concurrent `mkdir "$d/lock"` per round x 50 rounds): 46/50 rounds had 2 to 5 simultaneous winners; switching to `set -C; printf '%s\n' "$i" > "$d/lock"` had 0/50 multi-winner rounds.
2. Unfixed `origin/master` `_check_cache_put` under 16 CPU burners: failed `11/12` with `DIAG STALE_RECLAIM me=45975 seen_holder=45937 actual_pid=46015` and `DIAG TRAP_MISMATCH me=46015 cur=46032`.
3. Locking disabled in `_check_cache_put` (`until` condition forced true) and tested with `/bin/bash tests/test-wave5-ax-ledger.sh`:

```
Command: /bin/bash tests/test-wave5-ax-ledger.sh (locking disabled)
Exit: 1
Output:
  FAIL 12 concurrent checks keep all 12 cache entries (got 3)
  FAIL the reclaimed lock is gone afterwards
  FAIL 6 concurrent writers reclaiming a dead lock keep all 6 entries (got 1)
  FAIL no lock, reclaim gate, or temp file is left after concurrent reclaim
  wave5-ax-ledger: 134 passed, 4 failed
Verdict: RED, as expected
```

After restoring `_check_cache_put`, `/bin/bash tests/test-wave5-ax-ledger.sh` returned exit 0 (`138 passed, 0 failed`).

## Not proven

- Other `mkdir`-based lock sites elsewhere in the repo (outside `_check_cache_put`) were not audited for `uutils mkdir 0.10.0` non-atomicity in this fix.

## Rollback

Single-function change in `lib/gate/gate-ledger.sh` plus test coverage and this verification note. `git revert` restores the previous `_check_cache_put` behavior with no persistent schema or state changes.
