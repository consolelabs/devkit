# Proof of done: docs-adr-critique-gate

## Summary

Codified the mandatory Pre-Code Cross-Family Spec/ADR Critique rule for `full` lane and hard-path changes across `docs/WORKFLOW.md`, `commands/spec.md`, `commands/design.md`, and `AGENTS.md` (with synced `.cursor/rules/repokit.mdc`, `docs/reference/FEATURES.md`, and `lib/adopt/agents-known.sha256`), plus a contract test with negative controls (`tests/test-spec-critique-contract.sh`).

## Green run

- Command: `bash tests/test-spec-critique-contract.sh && bash tests/test-listing-budget.sh && bash tests/test-agent-text-links.sh && bash tests/test-outcome-emit-sweep.sh && bash scripts/sync-generated.sh --check && bash scripts/check.sh`
- Exit: `0`
- Verdict: PASS
- Output:
```text
=== 1. Live repo contract check ===
  PASS live repo satisfies pre-code cross-family spec/ADR critique contract
=== 2. Dynamic gate-ledger.sh spec-critique recording check ===
  PASS gate-ledger.sh records bracketed spec-critique cleanly
=== 3. Negative controls (mutations must turn RED) ===
  PASS negative control 1: dropping different-model-family in docs/WORKFLOW.md fails
  PASS negative control 2: dropping tiny/normal exemption in commands/spec.md fails
  PASS negative control 3: dropping spec-critique ledger record in commands/design.md fails
  PASS negative control 4: dropping Pre-code spec/ADR critique pointer in AGENTS.md fails

=== Results: 6/6 passed ===
listing: 23185 B of 23500 B
test-listing-budget.sh: 3 passed, 0 failed
agent text: 89 docs, 384 refs checked
agent anchors/models: 93 docs, 7 anchors checked, 0 dead, 0 retired models
test-agent-text-links.sh: 6 passed, 0 failed
Passed: 51 / 51 (All outcome-emit-sweep tests passed.)
sync-generated: all generated files are in sync
Passed: 971 / 971 (All meta tests passed.)
check: all clear
```

## Negative controls

- NC1 (`test-spec-critique-contract.sh`): replacing `different-model-family` with `same-model-family` in `docs/WORKFLOW.md` fails (`docs/WORKFLOW.md: missing different-model-family requirement`).
- NC2 (`test-spec-critique-contract.sh`): removing the `tiny`/`normal` exemption in `commands/spec.md` fails (`commands/spec.md: missing tiny/normal exemption`).
- NC3 (`test-spec-critique-contract.sh`): removing `record <rid> spec-critique ran` in `commands/design.md` fails (`commands/design.md: missing bracketed spec-critique ledger record`).
- NC4 (`test-spec-critique-contract.sh`): removing the `Pre-code spec/ADR critique` pointer in `AGENTS.md` fails (`AGENTS.md: missing Pre-code spec/ADR critique pointer`).

## Regression sweep

- Command: `bash tests/run-all.sh --changed --time`
- Result: 84/84 suites passed (`ok` on every suite, including `test-lanes-data`, `test-adopt`, `test-hooks`, `test-spec-critique-contract`, `test-listing-budget`, `test-agent-text-links`, `test-sync-generated`, `test-contributor-contract`).
