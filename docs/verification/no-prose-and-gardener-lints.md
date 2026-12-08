# Verification: no-prose skill and G7-G9 gardener lints

Adds the reusable `no-prose` agent-text audit skill (`skills/no-prose/SKILL.md`, 1,450 B) and three pure-bash gardener lints wired into `scripts/check.sh` (`tests/test-suppression-creep.sh`, extended `tests/test-agent-text-links.sh`, and `tests/test-hard-rules-enforcers.sh`).

## Green run

| Check | Command | Exit | Result |
| --- | --- | --- | --- |
| G7 suppression-creep | `bash tests/test-suppression-creep.sh` | 0 | 914 files scanned, 259 total, 83 justified, 176 baseline, 0 new-unjustified; 5 passed |
| G8 agent-text-links | `bash tests/test-agent-text-links.sh` | 0 | 89 docs / 373 refs checked; 93 docs / 5 anchors / 0 dead / 0 retired models; 6 passed |
| G9 hard-rules-enforcers | `bash tests/test-hard-rules-enforcers.sh` | 0 | 30 rows (30 wired enforcers, 0 judgment-only); 5 passed |
| listing budget | `bash tests/test-listing-budget.sh` | 0 | 23,190 B of 23,500 B (310 B headroom); 3 passed |
| count claims | `bash tests/test-count-claims.sh` | 0 | 39 commands, 15 skills, 26 hooks, 32 agents; 3 passed |
| desc parity | `bash tests/test-desc-parity.sh` | 0 | 96 descriptions, 10 adapters; 5 passed |
| shellcheck | `shellcheck -S warning scripts/check.sh tests/test-agent-text-links.sh tests/test-suppression-creep.sh tests/test-hard-rules-enforcers.sh` | 0 | 0 warnings |
| bash 3.2 parse | `bash tests/test-bash32-parse.sh` | 0 | 274 shipped shell files parsed under `/bin/bash` 3.2 |
| full check | `bash scripts/check.sh` | 0 | all checks clear (meta 971/971) |
| changed suites | `bash tests/run-all.sh --changed` | 0 | 68/68 suites passed, 0 skipped |

```text
Command: bash tests/test-suppression-creep.sh && bash tests/test-agent-text-links.sh && bash tests/test-hard-rules-enforcers.sh && bash tests/test-listing-budget.sh
Exit: 0
Output:
  suppressions: 914 files scanned, 259 total, 83 justified, 176 baseline, 0 new-unjustified
  test-suppression-creep.sh: 5 passed, 0 failed
  agent text: 89 docs, 373 refs checked
  agent anchors/models: 93 docs, 5 anchors checked, 0 dead, 0 retired models
  test-agent-text-links.sh: 6 passed, 0 failed
  hard-rules: 30 rows (30 wired enforcers, 0 judgment-only)
  test-hard-rules-enforcers.sh: 5 passed, 0 failed
  listing: 23190 B of 23500 B
  test-listing-budget.sh: 3 passed, 0 failed
Verdict: PASS
```

## Negative controls (must go RED)

Each negative control runs the lint against a fresh temporary fixture tree with one planted fault.

### G7 negative control (unjustified suppression)

```text
Command: bash tests/test-suppression-creep.sh <fixture: bare # shellcheck disable=SC2086>
Exit: 1
Output:
  scripts/leak.sh:2: unjustified suppression (add inline reason: <why>): # shellcheck disable=SC2086
  suppressions: 1 files scanned, 1 total, 0 justified, 0 baseline, 1 new-unjustified
Verdict: RED
```

### G8 negative control (broken #heading-anchor and retired model ID)

```text
Command: bash tests/test-agent-text-links.sh <fixture: dead #missing-anchor and claude-3-5-sonnet>
Exit: 1
Output:
  agent text: 1 docs, 2 refs checked
  commands/a.md:1: retired model id `claude-3-5-sonnet`
  commands/a.md:1: dead anchor `../docs/live.md#missing-anchor`
  agent anchors/models: 1 docs, 1 anchors checked, 1 dead, 1 retired models
Verdict: RED
```

### G9 negative control (nonexistent enforcer path)

```text
Command: bash tests/test-hard-rules-enforcers.sh <fixture: hooks/ghost-enforcer.sh in hard-rules.tsv>
Exit: 1
Output:
  x.ghost: enforcer not found on disk: hooks/ghost-enforcer.sh
  hard-rules: 31 rows (30 wired enforcers, 0 judgment-only)
Verdict: RED
```

## Rollback

Revert this single commit. Removing `.agents/skills/no-prose/SKILL.md`, `tests/test-suppression-creep.sh`, `tests/baselines/suppression-creep.tsv`, `tests/test-hard-rules-enforcers.sh`, and reverting `scripts/check.sh`, `tests/test-agent-text-links.sh`, `docs/reference/skills.md`, `docs/reference/FEATURES.md`, and `CHANGELOG.md` restores the prior state with zero state or config migrations.
