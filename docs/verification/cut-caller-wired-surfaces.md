# Proof: remove surfaces that kept commands still called

Plan: `docs/design/kit-orca-unified-lifecycle.md` section 9, the rows whose callers had to be edited first. Of the two swing rows, `kit:get-api-docs` is cut and `/kit:docs` is untouched.

## Rows

Removed: `/kit:quiz-gate`, `/kit:pitch`, `lib/pitch.sh`, `/kit:prototype`, `/kit:test-plan-review-team`, `/kit:ui-design`, `/kit:visual-team`, `/kit:onboard`, `/kit:adopt`, `lib/adopt`, `lib/adopt.sh`, the adopt pointer, `/kit:kit-health`, `lib/cosmetic`, `kit:loop-engineering`, `lib/prove`, the `stats ceremony` verb, `kit:get-api-docs`.

Removed with them because nothing else used them: `lib/gate/quiz-gate.sh`, `lib/wrap/wrap-adopt.sh` (`bin/wrap adopt`), the `quiz_gate` module row, the `[adopt]`, `[prove]` and `[understand]` config keys, the adopt guide and figure.

Kept:

| Row | Why |
|---|---|
| `lib/onboard-detect.sh` | `install.sh` uses it to refuse wiring hooks next to the plugin; without it every hook would fire twice |
| `lib/loop` | `lib/gauntlet/stats.sh` sources its parser |
| `ceremony.py` behind the removed verb | the `ceremony_share` anomaly reads it |
| `ui-design` lane phase and ledger alias | ledger vocabulary; the phase is light, so no gate requires it |
| adopt markers and the ship-gate code that reads them | adopted repos keep their gates |

`lib/explain.sh` now has no caller. It stays.

## Caller check

Pattern: the removed command and script names. Scope: `commands/`, `hooks/`, `lib/`, `bin/`, `install.sh`, excluding dated proof and spec records.

| Ref | Hits |
|---|---|
| base `01d8c294` | 176 lines in 55 files |
| this branch | 0 |

Dated records under `lib/*/docs/` still name them in 4 files. The `<!-- kit:adopt -->` marker string stays in `hooks/context-readiness.sh`.

## Suites

| Run | Result |
|---|---|
| `test-meta`, `test-agent-skills`, `test-desc-parity`, `test-docs-wiring` | passed (one phase-count floor in `test-meta-vmodel-dispatch` updated to match) |
| `nice -n 10 bash tests/run-all.sh` | 274 suites; 12 failed and 23 timed out at host load 120 to 190 |
| the failures that followed from the cut, fixed and rerun | passed |
| `run-all.sh --failed`, 3 jobs, 900s floor | 58 suites; 56 passed |
| `test-doc-figures` alone | 60 passed, 0 failed |
| `test-flick` alone, private `TMPDIR` | 347 passed, 0 failed |
| after `kit:get-api-docs` was cut: `test-meta`, `test-meta-contract`, `test-agent-skills`, `test-desc-parity`, `test-docs-wiring`, `test-spec-depth`, `test-kit-foldin-hooks`, `test-skills-root`, `test-listing-budget` | passed |
| `shellcheck -S warning` over every changed script | clean |
| `scripts/pr-shape.sh` against the merge base | 0 failed |

`test-doc-figures` passes alone and failed 2 checks when run beside other suites; cause unknown. The `test-flick` check is "no token temp dir is left behind"; no flick file changed. CI runs the full suite on a quiet runner.

The host-state guard reported writes to `spec-drift-guard.log` and `.gate-check.cache`. The new log lines name other worktrees on this host, so live hooks wrote them.

## Negative control (negctl)

No removed row had a manifest row, so the control adds one for the removed `quiz-gate` command.

```
Command: bash lib/registry/agent-skills.sh check
Exit: 0 (green before mutation)
Output:
  agent-skills: 15 adapters fresh

Mutation: printf 'quiz-gate\tNone\n' >> integrations/agent-skills/manifest.tsv
Changed: integrations/agent-skills/manifest.tsv
Exit: 1 (under mutation, RED expected)
Output:
  agent-skills: quiz-gate: no commands/quiz-gate.md

Restore: git checkout HEAD -- integrations/agent-skills/manifest.tsv
Exit: 0 (green after restore)
Verdict: PASS
```

## Behaviour changes to know

- No kit command sets up a new repo. A repo turns the gates on by committing `docs/verification/README.md` and `[gate]` keys in `.kit.toml`.
- `/kit:test-write` runs on any `## Test plan`; no critique verdict is required.
- A `blind-spot` depth no longer starts a test-plan review. It still makes a normal-lane spec count as large, so the fresh-context validator runs.
- A `standard` depth no longer gets a light test-plan review.
- ID-824 is not finished: `lib/explain.sh`, `weekend-batch` and `/kit:absorb` remain in the engine.

## Rollback

Revert the merge commit. Nothing migrates data.
