# Verification: sha-ledger-ax-json

Wave 5A. Four changes:

1. `gate-ledger.sh record` ends a GATE row in ` | sha=<HEAD>` inside a git repo; `_check_cache_put` runs its read-modify-write in a subshell under a mkdir lock and no longer clears the caller's EXIT/TERM/INT traps.
2. `proof-ledger.sh override` ends its entry in ` | head=<HEAD>`; `is_overridden` covers that head, a commit it contains, and later inert commits only. A new behavioral commit after the override, an unknown head, or a rewritten branch fails closed. An entry with no `head=` keeps the old slug-wide match.
3. `--json` (one envelope, `devkit.<subsystem>.<verb>/1`) on classify `classify|check|escalate|floor`, gate-ledger `show|check`, proof-ledger `check`, `wrap scan`, `wrap default-branch` and `install.sh`. Usage errors exit 64 in `classify.sh`, `gate.sh`, `role-classify.sh` and `route-suggest.sh` (abstain stays 2).
4. `_wrap_repo_lock_acquire` arms its traps before each attempt and defers INT/TERM/HUP during the mkdir-to-token handshake, so no wrap verb leaks a lock dir.

## Green run

```text
Command: bash tests/test-wave5-ax-ledger.sh
Exit: 0
Output: wave5-ax-ledger: 136 passed, 0 failed

Command: for t in test-gate-ledger-actions test-gate-ledger-amend test-gate-ledger-check-cache \
           test-gate-ledger-history test-gate-ledger-inherit test-gate-ledger-override-via \
           test-gate-ledger-plan-record test-gate-ledger-report test-gate-ledger-usage \
           test-proof-override-order test-proof-visual-gate test-gate-validate-round \
           test-lane-classify test-install-state-machine test-wrap-worker-hygiene \
           test-wrap-apply test-shared-lookups test-bash32-parse; do bash tests/$t.sh; done
Exit: 0
Output:
gate-ledger actions: all passed
gate-ledger amend: 39/39 passed
All gate-ledger check cache tests passed.
=== 9/9 passed, 0 failed ===
inherit: 82/82 passed
passed 20, failed 0
=== 70/70 passed ===
=== 8/8 passed, 0 failed ===
gate-ledger usage: 14/14 passed
ALL PASS (5/5)
test-proof-visual-gate: all 35 passed
=== results: 202/202 pass, 0 fail ===
=== 46/46 passed, 0 failed ===
PASS=79 FAIL=0
test-wrap-worker-hygiene: all 25 passed
test-wrap-apply: all 469 passed
test-shared-lookups: all 15 passed
test-bash32-parse: PASS under /bin/bash (3.2) (275 shipped shell files parsed; wrap session and report-lint runtime verified)
Verdict: PASS
```

`tests/test-wave5-ax-ledger.sh` also passes with `bash` resolved to `/bin/bash` 3.2 (136 passed, 0 failed).

## NEGATIVE CONTROL

Each fix was run against `origin/master`'s copy of the same file, with the same harness.

```text
Command: lock harness (TERM sent from inside _sweep_lock_write_meta, right after the lock mkdir)
Output:
master lib/wrap/wrap-common.sh: exit=143 lock dirs left=1
branch lib/wrap/wrap-common.sh: exit=143 lock dirs left=0
Result: RED as expected on master (the lock dir leaks), GREEN on the branch

Command: 12 concurrent `gate-ledger.sh check tiny c<i>` on aged ledgers, then count cache entries
Output:
master run 1: 3 of 12
master run 2: 3 of 12
master run 3: 3 of 12
branch: 12 of 12
Result: RED as expected on master (entries lost), GREEN on the branch

Command: bash -c 'trap "echo CALLER-EXIT" EXIT; source gate-ledger.sh check tiny t1'
Output:
master: rc=0 (no CALLER-EXIT: the caller's trap was cleared)
branch: rc=0, CALLER-EXIT
Result: RED as expected on master, GREEN on the branch

Command: override at a Makefile commit, then commit config.yaml, then proof-ledger.sh check (reused slug)
Output:
master: stale-override check exit=0
branch: stale-override check exit=1
Result: RED as expected on master (the old override waives the new behavioral commit), GREEN on the branch
Verdict: RED, as expected: every control fails on master and passes on the branch
```

## Known red left for integration

- `tests/test-meta-docs-registry.sh`: `docs/reference/FEATURES.md is fresh` fails because this change's new test file shifts two generated test counts. The file is generated and outside this builder's files; regenerate it once after the Wave 5 merge with `bash lib/registry/feature-registry.sh generate`.

Verdict: PASS
