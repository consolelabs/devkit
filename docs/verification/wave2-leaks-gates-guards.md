# Verification: Wave 2 (leak cleanup + gate/guard hardening + runner deflakes)

One wave, two halves merged on `feat/wave2-leaks-gates-guards-latency`. (a) Public-repo
hygiene: tenant, repo, account and host names redacted, a zero-tolerance tenant scan
added to `tests/test-no-personal-paths.sh` (wired through `scripts/check.sh`), the
`run-all.sh --changed` empty-diff explosion fixed, and the `mega --help` SIGPIPE flake
removed. (b) Push-time hardening: ship-gate, safety-gate, agent-guard, pr-merge,
secret-scan, proof-ledger and lane-classify now judge the pushed commit, refuse
unaccountable push shapes in adopted repos, enforce gates on force pushes, and fail
closed on unreadable input.

## Green run (integrated tree)

| Suite | Command | Exit | Result |
|---|---|---|---|
| tenant scan | `bash tests/test-no-personal-paths.sh` | 0 | 7/7 (was 6/7 before 2B: only flag was `lib/gate/proof-ledger.sh:252`) |
| push controls | `bash tests/test-ship-gate-hardening.sh` | 0 | 45/45 |
| guard controls | `bash tests/test-guard-hardening.sh` | 0 | 105/105 |
| impl-notes | `bash tests/test-ship-gate-impl-notes.sh` | 0 | 19/19 |
| identities | `bash tests/test-ship-gate-identities.sh` | 0 | 11/11 |
| profiles | `bash tests/test-ship-gate-profiles.sh` | 0 | 3 profiles x allow+block |
| cd-var | `bash tests/test-ship-gate-cd-var.sh` | 0 | 117/117 (1 fixture updated for the one-command rule) |
| command-words | `bash tests/test-ship-gate-command-words.sh` | 0 | 145/145 (1 fixture updated: push payload engages the parser) |
| coverage-map | `bash tests/test-ship-gate-coverage-map.sh` | 0 | 10/10 |
| default-push | `bash tests/test-ship-gate-default-push.sh` | 0 | 37/37 |
| fail-closed | `bash tests/test-ship-gate-fail-closed.sh` | 0 | 12/12 |
| refs-block | `bash tests/test-ship-gate-refs-block.sh` | 0 | 122/122 |
| review-verdict | `bash tests/test-ship-gate-review-verdict.sh` | 0 | 60/60 |
| hooks | `bash tests/test-hooks.sh` | 0 | 843/843 |
| lanes-data | `bash tests/test-lanes-data.sh` | 0 | pass |
| spec-find | `bash tests/test-spec-find.sh` | 0 | 55/55 |
| gate-opt-out | `bash tests/test-gate-opt-out.sh` | 0 | all pass |
| gate-opt-in | `bash tests/test-gate-opt-in.sh` | 0 | all pass |
| lane-effective | `bash tests/test-lane-effective.sh` | 0 | 64/64 |
| codex-hooks | `bash tests/test-codex-hooks.sh` | 0 | 117/117 |
| mega-merge | `bash tests/test-mega-merge.sh` | 0 | 80/80 |
| mega-gate-parity | `bash tests/test-mega-gate-parity.sh` | 0 | 12/12 |
| merge-command | `bash tests/test-merge-command.sh` | 0 | 186/186 |
| front-door | `bash tests/test-front-door-advisory.sh` | 0 | 21/21 |
| plugin-root-space | `bash tests/test-hooks-plugin-root-space.sh` | 0 | 4/4 |
| registry-freshness | `bash tests/test-registry-freshness-guard.sh` | 0 | 26/26 |
| wrap-land | `bash tests/test-wrap-land.sh` | 0 | 894/894 |
| wrap-land-gate | `bash tests/test-wrap-land-gate.sh` | 0 | 20/20 |
| wrap-merge-gate | `bash tests/test-wrap-merge-gate.sh` | 0 | 40/40 |
| wrap-ship | `bash tests/test-wrap-ship.sh` | 0 | 120/120 |
| wrap-deploy | `bash tests/test-wrap-deploy.sh` | 0 | 176/176 |
| clean-room | `bash tests/test-clean-room.sh` | 0 | 74/74 |
| shared-lookups | `bash tests/test-shared-lookups.sh` | 0 | 15/15 |
| runs-dashboard | `bash tests/test-runs-dashboard.sh` | 0 | 50/50 consecutive |
| run-all-changed | `bash tests/test-run-all-changed.sh` | 0 | 15/15 |
| bash32-parse | `bash tests/test-bash32-parse.sh` | 0 | 275 files parsed |
| config | `test-config-registry.sh` + `test-modules-table.sh` + `test-config.sh` | 0 | 60 + 66 + selftest |
| meta-docs-registry | `bash tests/test-meta-docs-registry.sh` | 0 | 124/124 (FEATURES.md regenerated) |
| python | `pytest lib/adapters/tests/test_github.py lib/sync/tests/test_core.py` | 0 | 124/124 |
| observe | `smoke.sh` + `test-vps-report.sh` | 0 | 120 + 14 |
| repohygiene | `bash tests/test-repohygiene.sh` | 0 | 100/100 |
| state-check | `bash tests/test-state-check.sh` | 0 | 124/124 |
| wrap-merge | `bash tests/test-wrap-merge.sh` | 0 | 288/288 |
| wrap-report-lint | `bash tests/test-wrap-report-lint.sh` | 0 | 197/197 |
| board-brief | `bash tests/test-board-brief.sh` | 0 | 260/260 |
| harvest-sweep | `bash tests/test-harvest-sweep.sh` | 0 | 663/663 |
| update-check | `bash tests/test-update-check-notice.sh` | 0 | 37/37 |
| ship-pr-body | `bash tests/test-ship-pr-body-verified.sh` | 0 | 7/7 |
| install-self-symlink | `bash tests/test-install-self-symlink.sh` | 0 | pass |
| sync-characterize | `bash tests/test-sync-characterize.sh` | 0 | 13/13 |

## Negative controls (must go RED)

```
Command: KIT_UNDER_TEST=<detached worktree of origin/master> bash tests/test-ship-gate-hardening.sh
Exit: 1
Output:
  PASS=28 FAIL=17
  NOT ok - HEAD~1 without notes blocks
  NOT ok - the block is MISSING-NOTES
  NOT ok - adopted repo, missing gates, --force blocks
  NOT ok - unadopted repo, --force names the missing gate
  NOT ok - bare push from feat/x tracking origin/main blocks
  NOT ok - push.default upstream: naming only the branch blocks
  NOT ok - payload 'not json' blocks
  NOT ok - no jq on PATH blocks
  (+9 more of the same class)
Verdict: RED (the 17 failures are exactly the new guards master lacks)
```

```
Command: bash tests/test-no-personal-paths.sh   (temp-repo negative control, same run)
Exit: 0
Output:
  ok - negative control: strict scan flags a planted tenant name
  ok - negative control: monitor name flags in live docs, exempt in dated records
Verdict: planted strict token + planted bare monitor name both flagged;
  the dated-record exemption verified in the same run
```

```
Command: unset CI KIT_RUN_ALL; bash tests/run-all.sh --changed --list   (clean-diff fixture repo)
Exit: 0
Output: tests/test-lint.sh   (the always-on lint alone, not the 4-suite glob;
  CI=true and KIT_RUN_ALL=1 still expand to 'all 4 suites passed')
Verdict: PASS
```

## Rollback

Everything ships inside one PR; nothing touches a live service or data store.
Before merge: close the PR and delete `feat/wave2-leaks-gates-guards-latency`.
After merge: `git revert -m 1 <merge-sha>` on master (merge commit) or revert the
three integration commits; the builder commits `03e805fa` and `0156148c` revert
independently since they touch disjoint files. The push-time guards only gain
stricter checks, so a rollback restores the previous, looser behavior.

## Integration notes

- Merge conflict on `docs/reference/FEATURES.md` only; resolved by regenerating with
  `lib/registry/feature-registry.sh generate` (freshness `check` exits 0).
- Two stale fixture expectations fixed during integration, no product code touched:
  `test-ship-gate-cd-var.sh` (the adopted live sample now correctly fails closed as
  unaccountable under the one-command rule, still never judged `lands on 'main'`) and
  `test-ship-gate-command-words.sh` (the OS_ACTIVITY_MODE spy payload switched to a push,
  since the non-push fast path spawns no children).
- `shellcheck -S warning` on every changed shell file: zero warnings beyond the
  origin/master baseline (two gates actually lost pre-existing warnings).
- Dated records (specs, decisions, CHANGELOG history, proof-of-done files) keep recorded
  names by design; the tenant scan exempts only CHANGELOG.md and dated-record paths for
  the bare monitor name, never for strict patterns.
