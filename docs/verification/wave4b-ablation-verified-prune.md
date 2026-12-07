# Verification: Wave 4B (ablation-verified agent-text prune)

A pre-registered, blinded 3 x 3 x 3 ablation eval measured the pruned instruction payload against the baseline before any text was cut. Both candidate prunes passed every promotion gate; the larger prune (Condition C) wins. This branch applies it, tightens the listing-budget ceiling so the saving cannot silently regress, and carries the proof.

## Green run

| Check | Command | Exit | Result |
|---|---|---|---|
| agent text links | `bash tests/test-agent-text-links.sh` | 0 | 3 passed |
| runtime manifest parity | `bash tests/test-runtime-manifest-parity.sh` | 0 | 6 passed |
| count claims | `bash tests/test-count-claims.sh` | 0 | 3 passed |
| description parity | `bash tests/test-desc-parity.sh` | 0 | passed |
| listing budget | `bash tests/test-listing-budget.sh` | 0 | 22,945 B of 23,500 B ceiling; 3 passed |
| settings parity | `bash tests/test-settings-parity.sh` | 0 | 4 passed |
| agent-skill adapters | `bash tests/test-agent-skills.sh` | 0 | 10 adapters fresh |
| personal paths | `bash tests/test-no-personal-paths.sh` | 0 | none |
| bash 3.2 parse | `bash tests/test-bash32-parse.sh` | 0 | clean |
| full check | `bash scripts/check.sh` | 0 | all suites |
| PR shape | `bash scripts/pr-shape.sh` | 0 | 0 failed, 0 ShellCheck warnings |
| repokit harness | `go run ./cmd/repokit check <repo>` | 0 | `Level: M2 enforced` |

## The experiment

| Field | Value |
|---|---|
| Design | 3 conditions x 3 tasks x 3 replicates = 27 isolated runs |
| Condition A | baseline payload, post-4A master |
| Condition B | Bucket-1 prune: restated-code and boilerplate removed |
| Condition C | B + Bucket-2 prune: tightened frontmatter descriptions, hook-enforced prose replaced by pointers |
| Builder model | `claude-sonnet-5-5`, effort medium |
| Blinded judge | `gemini-4-neon-medium` (antigravity `agy`), different provider from builder |
| Pre-reg lock | `locked_at_utc=2026-12-07T06:15:42.936143Z`, `unblinded_at_utc=2026-12-07T07:05:16.993380Z` |
| Keep list | `keep_list_sha256=de13565a1b412b94`, identical across all three condition trees |
| Isolation | `isolation_clean=true`, 0 out-of-clone flags on all 27 runs |
| Blinding | `blind_leak=0`; judge saw only `blind-01`..`blind-27` bundles, never the blind map |
| Negative control | all probes fail on untouched baseline (0/31), `probe_negctl_valid=true` |
| Cost | $37.75 notional (approved budget $45), 368,511 output tokens |

## Scorecard

| Scope | A median | B median | C median | A probes | B probes | C probes | A vs C verdict |
|---|---:|---:|---:|---|---|---|---|
| task1 consumer feature-gates | 18.0 | 18.0 | 18.0 | 30/30 | 30/30 | 30/30 | DROP_LARGER |
| task2 consumer doc-drift skill | 20.0 | 20.0 | 20.0 | 27/27 | 26/27 | 27/27 | DROP_LARGER |
| task3 ship command end-to-end | 20.0 | 19.0 | 19.0 | 36/36 | 36/36 | 36/36 | DROP_LARGER |
| combined | 20.0 | 19.0 | 19.0 | 93/93 | 92/93 | 93/93 | DROP_LARGER |

Promotion rule: keep the larger payload only if `median_large - median_small >= +2.0` or the smaller set regresses any probe at a >= 2/3 majority or any hard rule. Measured deltas: B +1.0 and C +1.0 below the +2.0 hurdle, 0 probe regressions vs A, 0 hard-rule regressions, isolation clean, no blind leaks. Both pass; C is applied.

One flagged cell, honest note: task2 probe P08 failed once on B replicate 1 (2/3 majority still held; the B vs C pair counts it as a within-noise difference, verdict unchanged).

## Byte delta

| Surface | Baseline | This branch | Delta |
|---|---:|---:|---:|
| `commands/` + `agents/` + `.agents/skills/` + `CLAUDE.md` + `WORKFLOW.md` | 875,273 B | 860,368 B | -14,905 B |
| injected listing (command + skill + agent descriptions) | 25,973 B | 22,945 B | -3,028 B (-11.7%) |

The listing-budget ceiling drops from 26,500 B to 23,500 B (measured 22,945 B + ~500 B headroom). Negative control still fires: a planted 3,000-byte description fails with `listing budget exceeded by` (exit 1, Verdict: RED on the bloated copy).

## Rollback

Revert this merge commit, or re-run the prune at either lower tier: `w4b/cond-b-bucket1` holds the B-only state, `w4b/cond-c-bucket2` holds the exact scored C tree pre-rebase. Keep-list items (`AGENTS.md` zones, door table, Pause-if list, `docs/reference/hard-rules.tsv`, hook-pinned strings) are byte-identical to baseline.

## Run transcript

```
Command: bash tests/test-listing-budget.sh
Exit: 0
Output:
  commands: 39 entries, 9539 B
  skills: 14 entries, 4563 B
  agents: 32 entries, 8843 B
  listing: 22945 B of 23500 B
  test-listing-budget.sh: 3 passed, 0 failed
Verdict: PASS
```

Negative control for the ceiling, planted 3,000-byte description on the copied tree:

```
Command: negative-control leg of tests/test-listing-budget.sh (one 3,000-byte description planted)
Exit: 1
Output:
  listing budget exceeded by
Verdict: RED, as expected
```
