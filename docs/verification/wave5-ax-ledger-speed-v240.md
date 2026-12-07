# Verification: wave5-ax-ledger-speed-v240

Wave 5 integration: 5A `w5a/sha-ledger-ax-json` @ `e14f24e148d6cabf9a6ac110f8c957030c81aa4e` merged into
5B `w5b/test-speed-mktemp-learn-v240` @ `785a56cd` with zero file overlap and a clean merge.
Version rolled to 2.4.0.

## Changes

Wave 5A (ledger provenance, AX envelopes, lock handshake):

1. `gate-ledger.sh record` ends a GATE row in ` | sha=<HEAD>` inside a git repo; `_check_cache_put` runs its read-modify-write in a subshell under a mkdir lock and no longer clears the caller's EXIT/TERM/INT traps.
2. `proof-ledger.sh override` ends its entry in ` | head=<HEAD>`; `is_overridden` covers that head, a commit it contains, and later inert commits only. A new behavioral commit after the override, an unknown head, or a rewritten branch fails closed.
3. `--json` (one envelope, `devkit.<subsystem>.<verb>/1`) on classify `classify|check|escalate|floor`, gate-ledger `show|check`, proof-ledger `check`, `wrap scan`, `wrap default-branch` and `install.sh`. Usage errors exit 64 in `classify.sh`, `gate.sh`, `role-classify.sh` and `route-suggest.sh` (abstain stays 2).
4. `_wrap_repo_lock_acquire` defers INT/TERM/HUP during the mkdir-to-token handshake, so no wrap verb leaks a lock dir.

Wave 5B (suite speed, mktemp lint, learn retirement, 2.4.0):

5. `tests/lib/suite-times.sh` reads through a bounded tail window; `run-all.sh --times expected` completes in <1s against a 50,000-line log and no longer blocks on a TTY stdin.
6. `test-ceremony-fits-diff.sh`, `test-lanes-data.sh`, `test-wrap-apply.sh` clone cksum-keyed fixture templates through `_cp_fast` (clonefile, reflink, plain copy fallback) instead of rebuilding every repo fixture; assertion counts unchanged.
7. `tests/test-mktemp-cleanup.sh` lints `hooks/`, `lib/gate/` and `lib/wrap/` for unguarded `mktemp` sites; a planted unguarded site goes RED. `wrap-rebase.sh` lost a real temp-file leak on a failed changelog merge; `negctl.sh`'s `--at` export dir is marked `mktemp-keep`.
8. `bin/learn` removed (the deprecation gate's retirement), VERSION/tool.toml/both plugin.json bumped to 2.4.0.

Integration only:

9. `FEATURES.md` regenerated; `ledger-event-schema.md` documents ` | sha=` and ` | head=`; `install.md` documents `install.sh --json`; CHANGELOG rolled to `[2.4.0] - 2026-12-07`.
10. ShellCheck cleanup so the merged diff is warning-free: `wrap-common.sh` and `wrap-scan.sh` gained `shellcheck shell=bash` directives, SC2034 disables on caller-read globals, and literal-tilde `\~` case patterns (were `~` in quotes, which expands); `test-bin-forwarders.sh` SC2319 sites use `v=0; cond || v=1` instead of `$?` after a condition.

## Green run

```text
Command: bash tests/test-wave5-ax-ledger.sh
Exit: 0
Output: wave5-ax-ledger: 136 passed, 0 failed

Command: LAND_CACHE=0 bash tests/test-wrap-land.sh
Exit: 0
Output: test-wrap-land: 894 passed, 0 failed (18 sections, cache disabled)

Command: bash tests/test-mktemp-cleanup.sh
Exit: 0
Output: 78 shell files scanned, 89 mktemp sites, all guarded or marked keep;
        planted unguarded site flagged (negative control RED as expected)

Command: bash tests/test-run-all-times.sh
Exit: 0
Output: 41/41 passed; `expected` answers in ~78ms against a 50,000-line timing log

Command: bash tests/test-no-personal-paths.sh
Exit: 0
Output: 7/7 passed

Command: bash tests/test-bash32-parse.sh
Exit: 0
Output: PASS under /bin/bash (3.2), 274 shipped shell files parsed

Command: six gardener lints (test-agent-text-links, test-runtime-manifest-parity,
         test-count-claims, test-desc-parity, test-listing-budget, test-settings-parity)
Exit: 0
Output: all green

Command: bash scripts/check.sh
Exit: 0
Output: test-meta.sh 946/946 passed; every lint clear at version 2.4.0

Command: (repokit checkout) go run ./cmd/repokit check <repo>
Exit: 0
Output: Level M2 enforced; S1-S7 green; BLD-05 waived with a recorded reason

Command: bash scripts/pr-shape.sh (BASE_SHA/HEAD_SHA/PR_TITLE/PR_BODY set)
Exit: 0
Output: all checks ok; 0 shellcheck findings at severity warning on changed shell scripts
Verdict: PASS
```

## Before / after suite timings (Wave 5B)

A/B pairs run orig-vs-new in parallel under identical machine load; assertion counts equal.

```text
test-lanes-data.sh:       orig 5m13s  new 4m57s  (-5%)
test-ceremony-fits-diff.sh: orig 6m28s  new 5m55s  (-8%)
test-wrap-apply.sh:       orig ~4m13s  new ~4m06s  (-1.5%); all 469 assertions pass
```

The residual cost is SUT subprocess invocation time, not fixture overhead.

## NEGATIVE CONTROL

```text
Command: plant `mktemp` without a cleanup guard into lib/gate/bad.sh, run test-mktemp-cleanup.sh
Output: lint flags bad.sh:<line> as unguarded
Result: RED as expected

Command: run `run-all.sh --times expected` through suite-times.sh against a synthetic
         50,000-line timing log, measuring wall clock
Output: ~78ms, accurate expected durations
Result: GREEN (pre-fix the read was unbounded and `expected` blocked on TTY stdin)

Command: Wave 5A controls (from docs/verification/sha-ledger-ax-json.md)
Output: lock-dir leak, cache loss, cleared caller trap, and stale-override waiver all
        RED on master copies, GREEN on the merged tree
Verdict: RED as expected on master, PASS on the branch
```

## Known pre-existing red

- `tests/test-bin-forwarders.sh`: `precedent find --surface records` exits 141 (SIGPIPE) in an
  empty directory on this machine. Reproduces on `origin/master` unchanged; outside Wave 5 scope.

## Rollback

The merge is two disjoint file sets; reverting the integration commit restores `w5b` at `785a56cd`,
and `git reset --hard e14f24e1` restores the pure 5A tree. No data-format or ledger-migration step
was added by the integration itself; the `sha=`/`head=` row fields degrade to the pre-5A slug match
when absent.

Verdict: PASS
