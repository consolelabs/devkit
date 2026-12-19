# Proof: remove surfaces that nothing calls

Plan: `docs/design/kit-orca-unified-lifecycle.md` section 9, the rows with no caller.

## Caller check

13 rows removed. 2 rows kept because a kept surface calls them:

| Row | Caller |
|---|---|
| `kit:data-etl-worker` | `lib/classify/role-classify.sh` `agent-for`, which `commands/execute.md` dispatches |
| `lib/explain.sh` | `lib/gate/quiz-gate.sh` runs it for ordering and recorded tests |

## Suites

| Run | Result |
|---|---|
| `tests/test-meta.sh`, `test-agent-skills.sh`, `test-desc-parity.sh`, `test-docs-wiring.sh` | exit 0 |
| `nice -n 10 bash tests/run-all.sh` (timeout floor 300s, host load about 30) | 171 suites; one failed, `test-flick` |
| `tests/test-flick.sh` alone, private `TMPDIR` | 347 passed, 0 failed |

The `test-flick` failure under load was the process-timing check "curl really was in flight". The cut touches no flick file.

The same run reported one host-state write, `hooks/spec-drift-guard.log`. Its new lines name other worktrees on this host, so a live hook wrote it.

## Negative control (negctl)

No removed row had a manifest row, so the control adds one for the removed `explain` command.

```
Command: bash lib/registry/agent-skills.sh check
Exit: 0 (green before mutation)
Output:
  agent-skills: 15 adapters fresh

Mutation: printf 'explain\tNone\n' >> integrations/agent-skills/manifest.tsv
Changed: integrations/agent-skills/manifest.tsv
Exit: 1 (under mutation, RED expected)
Output:
  agent-skills: explain: no commands/explain.md

Restore: git checkout HEAD -- integrations/agent-skills/manifest.tsv
Exit: 0 (green after restore)
Verdict: PASS
```

## Suite that failed under load, rerun alone

Command: `TMPDIR=<private dir> nice -n 10 bash tests/test-flick.sh`

Exit: 0

Output:
```
flick: 347 passed, 0 failed
```

## Test changes that follow from the cut

- `tests/test-listing-budget.sh`: ceiling 23500 to 19955. The listing went from 22825 to 19280 bytes, so the headroom stays about the same and the 3,000-byte negative control still fails.
- `tests/test-skills-root.sh`: skill floor 14 to 13.
- The structural agent gate moved to `tests/lib/agent-gate.sh`; three suites call it.
- The `stats.sh` and corpus pins moved to `tests/test-gauntlet-stats.sh`.

## Rollback

Revert the merge commit. Nothing migrates data.
