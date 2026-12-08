# Proof: sync repokit harness and dual-mode guards

## Green run

Command: repokit check . && bash scripts/check-owners.sh && bash scripts/secret-scan.sh && bash scripts/check-no-tenant-leak.sh && bash tests/test-repokit-harness.sh && bash tests/test-guard-hardening.sh && bash tests/test-contributor-contract.sh && bash tests/test-meta-vmodel-dispatch.sh && bash tests/test-adopt.sh
Exit: 0
Output:
```text
Level: M2 enforced (31 of 32 pass, 1 waived; agents_bytes=4082, always_loaded_bytes=9841, 0 agents_size_max warnings)
owners: 14 paths, all have a row
secret-scan: 2400 tracked files, no secret found
check-no-tenant-leak: PASS (2393 tracked files, 0 leaks)
Passed: 11 / 11 (test-repokit-harness.sh)
PASS=130 FAIL=0 (test-guard-hardening.sh)
contributor-contract: 16 passed, 0 failed
Passed: 75 / 75 (test-meta-vmodel-dispatch.sh)
PASS=98 FAIL=0 (test-adopt.sh)
```
Verdict: PASS

## Rollback

Revert this PR commit(s) on `master` via `git revert` to restore the prior harness scripts, `.github/workflows/repokit.yml`, `AGENTS.md`, `.cursor/rules/repokit.mdc`, and `lib/adopt/agents-known.sha256` (no runtime data or remote state is mutated).

## NEGATIVE CONTROL

Command: bash scripts/check-owners.sh
Exit: 1
Output:
```text
owners: FAIL
  no owner row: scripts/check-no-tenant-leak.sh
```
Verdict: RED, as expected

Broke: `sed -i.bak '/check-no-tenant-leak/d' docs/team/OWNERS.md && rm -f docs/team/OWNERS.md.bak` (changed: `docs/team/OWNERS.md`). Restored with `git checkout`; the tree is clean and the test is green again (exit 0).
