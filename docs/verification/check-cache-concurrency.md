# Verification: concurrent check cache writes dropped entries

Observed on `consolelabs/devkit` `master` CI run `47962023395` (`f6d8d732`, `test (ubuntu-latest, shard 3/5)`): `test-wave5-ax-ledger.sh` failed with `FAIL 12 concurrent checks keep all 12 cache entries (got 10)`.

## Cause

TOCTOU stale-lock theft in `_check_cache_put` (`lib/gate/gate-ledger.sh`), followed by a cascading `EXIT` trap mismatch:

1. Waiter B failed `mkdir "$lock"` and read `holder="$(cat "$lock/pid")"` from normal writer A.
2. Writer A finished its atomic cache rewrite, removed `$lock` in its `EXIT` trap, and exited (PID A became dead).
3. Writer C immediately acquired `$lock` and wrote its own PID to `$lock/pid`.
4. Waiter B resumed at `! kill -0 "$holder"` (true because PID A had exited normally) and ran `mv "$lock" "$lock.stale.$me" && rm -rf "$lock.stale.$me"`, stealing writer C's live lock.
5. Another waiter acquired `$lock` while C was still inside the read-modify-write critical section; both rewrote `.gate-check.cache` concurrently, silently overwriting one entry.
6. When C exited, its unconditional `EXIT` trap (`rm -rf "$lock"`) deleted the new holder's lock as well.

Reproduced locally under 16 CPU burners with instrumented `_check_cache_put` (round 4: `got 11/12`):

```
DIAG STALE_RECLAIM me=45975 seen_holder=45937 actual_pid=46015
DIAG TRAP_MISMATCH me=46015 cur=46032
```

Secondary hardening: the spinlock wait cap (`60 * 0.05s` = ~3s) and per-poll `cat`/`head` forks added unnecessary contention under 2-vCPU CI load.

## Fix

- Serialize stale-lock reclamation in `_check_cache_put` through a sibling reclaim gate (`$file.lock.reclaim`) and re-verify inside the gate that `$lock/pid` still equals the dead `$holder` before moving `$lock` aside. Because a normal writer removes `$lock` before exiting, `$cur` only matches a dead `$holder` when that holder genuinely died while holding `$lock`.
- Guard the subshell `EXIT` trap with `lock_held` and ownership verification (`[ -z "$cur" ] || [ "$cur" = "$me" ]`), and clean `$reclaim` on exit if held (`reclaim_held=1`).
- Replace per-poll `cat "$lock/pid"` and `head -n 1 "$file"` subshells with bash `read` builtins, prefer `$BASHPID` with `exec sh -c 'echo $PPID'` fallback for Bash 3.2, and raise the bounded wait cap from 60 to 200 polls (~10s max).
- Add a concurrent dead-lock reclaim test (6 concurrent writers reclaiming a dead lock and keeping all 6 entries with zero leftover lock/reclaim/temp files) in `tests/test-wave5-ax-ledger.sh`.

## Green run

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

Stress loop (25 consecutive rounds of 12 concurrent `/bin/bash` checks under 16 CPU burners):

```
Command: stress.sh 25 16 (25 rounds x 12 concurrent checks, 16 CPU burners, /bin/bash 3.2)
Exit: 0
Output:
  STRESS RESULT (rounds=25 burners=16): 25/25 PASS, 0 FAIL
Verdict: PASS
```

Additional checks (all exit 0):
- `bash tests/test-bash32-parse.sh`: `PASS under /bin/bash (3.2) (275 shipped shell files parsed)`
- `shellcheck -S warning lib/gate/gate-ledger.sh tests/test-wave5-ax-ledger.sh`: 0 warnings
- `bash tests/run-all.sh --changed --time`: `all 85 suites passed, 0 skipped for missing tooling`
- `bash scripts/check.sh`: `check: all clear` (971/971 meta tests, owners, secret scan, gardener checks)

## Negative control

1. Unfixed `origin/master` `_check_cache_put` under 16 CPU burners: failed `11/12` with `DIAG STALE_RECLAIM me=45975 seen_holder=45937 actual_pid=46015` and `DIAG TRAP_MISMATCH me=46015 cur=46032`.
2. Locking disabled in `_check_cache_put` (`until mkdir "$lock"` replaced with `until true`) and tested with `/bin/bash tests/test-wave5-ax-ledger.sh`:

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

- Linux Ubuntu 26.04 (2-vCPU GitHub Actions runner) was simulated locally with 16 CPU burners on macOS; the PR CI run will verify directly on `ubuntu-latest`.

## Rollback

Single-function change in `lib/gate/gate-ledger.sh` plus test coverage and this verification note. `git revert` restores the previous `_check_cache_put` behavior with no persistent schema or state changes.
