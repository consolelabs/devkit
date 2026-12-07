# Verification: Wave 4A (gardener lints and live weeds)

Six deterministic lints run in `scripts/check.sh` and in the always-on set of `tests/run-all.sh`. The weeds they and the audit found are pulled. No command or agent body was pruned.

## Green run

| Check | Command | Exit | Result |
|---|---|---|---|
| agent text links | `bash tests/test-agent-text-links.sh` | 0 | 88 docs, 374 refs, 0 dead; 3 passed |
| runtime manifest parity | `bash tests/test-runtime-manifest-parity.sh` | 0 | claude, codex, agy, devin: 12 guards each (9 PreToolUse, 3 Stop); 6 passed |
| count claims | `bash tests/test-count-claims.sh` | 0 | disk: 39 commands, 14 skills, 26 hooks, 32 agents; 3 passed |
| description parity | `bash tests/test-desc-parity.sh` | 0 | 95 descriptions, 10 adapters; 5 passed |
| listing budget | `bash tests/test-listing-budget.sh` | 0 | 25,973 B of 26,500 B; 3 passed |
| settings parity | `bash tests/test-settings-parity.sh` | 0 | 28 hooks in each table; 4 passed |
| all six together | same six, one after another | 0 | about 3 seconds |
| repokit harness | `go run ./cmd/repokit check <repo>` | 0 | `Level: M2 enforced`, `31 of 32 pass, 1 waived` (BLD-05), no BLD-04 warning |

Each suite also passes under stock macOS `/bin/bash` 3.2.

## Negative controls (must go RED)

Each lint takes a tree as its argument. Every run below lints a clone of this branch with one planted fault.

```
@RED@
```

Verdict: RED, as expected, six of six. Each suite also runs its own negative control on every pass and checks the reason, not only the exit code.

## Weeds

| Weed | What was true | What changed |
|---|---|---|
| Two research citations | Not dead: both resolve at the public tag `history/2026-10-27`. They read like tree paths | Each now says "archived, not in the tree" and gives the `git show` command |
| `12 PreToolUse/Stop guards` in `AGENTS.md` | Correct: the manifests wire 12 | No edit; the parity lint now holds every live guard count to the manifests |
| `11 of 29 commands` in `docs/WORKFLOW.md` | A dated audit figure with its date on another line | Marked as a dated snapshot; the `9 commands` line beside it too |
| `_meta/megagoals/` in `commands/wayfind.md` | Adopters have no `_meta/` | One note: use `docs/plans/<slug>/` |
| Two invalid YAML descriptions (found by the new lint) | `ui-acceptance-verifier` and `system-design` held an unquoted colon-space | Quoted one, reworded the other by one character |
| Three memory notes over budget | 1,340, 1,623 and 1,290 characters | 1,052, 1,149 and 1,059 characters |

## Limits

- The link lint reads backticked paths outside code fences. Paths inside a longer backticked command are not checked.
- `history/<tag>:<path>` pointers are skipped, because a CI clone may lack the tag.
- The listing budget counts 20 bytes of overhead per entry, as the audit did.

## Rollback

Revert the merge commit. Only tests, `scripts/check.sh` and text change; no hook, gate or installer does.
