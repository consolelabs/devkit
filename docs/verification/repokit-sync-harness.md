# Proof: repokit harness sync and agent-text trim

## Negative control: the tree before this change

- Command: `repokit check <copy of the base commit 3cd56527>`
- Exit: 0 (repokit check reports warnings, it does not fail)
- Output:
  ```
  warn: BLD-01 agents_size_max: always-loaded agent text is 10335 B (soft limit 10000 B)
  warn: harness-contract-lag scripts/pr-shape.sh has no contract line (binary expects contract 8)
  warn: harness-contract-lag scripts/pr-merge.sh has no contract line (binary expects contract 4)
  warn: harness-contract-lag scripts/agent-guard.sh has no contract line (binary expects contract 1)
  warn: harness-contract-lag scripts/agent-lessons.sh has no contract line (binary expects contract 1)
  ```
- Verdict: RED, as expected. This is the negative control: the base tree carries the BLD-01 and four contract-lag warnings.

## Green: this branch

- Command: `repokit check`
- Exit: 0
- Output:
  ```
  warn: CI-07 test.yml: runs on every pull_request change, with no paths: or paths-ignore: filter ...
  warn: harness-contract-lag scripts/pr-merge.sh has no contract line (binary expects contract 4)
  Controls: 31 of 32 pass, 1 waived (profile public-app)
  ```
- Verdict: PASS for BLD-01 (always-loaded text is now 9417 B) and the contract lag of pr-shape, agent-guard and agent-lessons. Two warnings stay: CI-07 (test.yml is outside this change) and pr-merge contract lag (kept on purpose, see below).

## Why pr-merge.sh keeps no contract line

`scripts/pr-merge.sh` is the devkit guard: a harness PR needs a recorded yes (approving review or owner comment) and `agent_author` is honored. The repokit Go contract-4 guard accepts a bare `--allow-harness-change=<head sha>` and has no `agent_author`. Adopting contract 4 would weaken MRG-06, so the Bash guard stays and the warning stays until repokit supports both.

## Suites run

`tests/test-{no-personal-paths,agent-text-links,runtime-manifest-parity,count-claims,desc-parity,listing-budget,settings-parity,suppression-creep,hard-rules-enforcers,mktemp-template-guard,repokit-harness,ship-gate-hardening,guard-hardening,secrets-guard-no-jq,adopt,meta,meta-contract,meta-plugin-hooks,meta-vmodel-dispatch,pipefail-sigpipe-lint,locale-temp-env-lint,sync-generated,wave5-ax-ledger}.sh`: all pass.
