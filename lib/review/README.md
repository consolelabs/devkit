# review

`pack-review.sh` runs a packed one-shot PR review. The script gathers the evidence; two tool-free model calls judge the same pack in parallel and the script merges them.

| Pass | Looks for |
|---|---|
| A | code correctness |
| B | a missed MUST or acceptance line in the PR description or a cited `docs/**/(DESIGN\|SPEC)*.md` |

A blocker from either pass gives `REQUEST_CHANGES`. Blockers in the same file within 3 lines merge and keep both texts. A failed pass gives exit 2.

```bash
bash lib/review/pack-review.sh owner/repo#N [--sha <oid>] [--role gemini|claude_light] [--test-cmd '<cmd>'] [--mutants]
```

| Exit | Meaning |
|---|---|
| 0 | APPROVE |
| 1 | REQUEST_CHANGES |
| 3 | NEEDS_CONTEXT: run the full tool-using review |
| 2 | tool error, including a reviewer that tried a tool |

- The role's agent, model and effort come from `[reviewers]` in `policy/review-policy.toml`.
- The pack carries the CI checks and commit statuses (`cloud-verify`) on the head.
- On the Mini, never run a full or `-race` suite through `--test-cmd` or `--mutants`.
- The pack is capped at 400 KB. Skipped files are listed in the prompt.
- `agy` runs with every tool denied, because print mode runs tools without asking.
- `--test-cmd` and `--mutants` run PR code on this host under a 20 min cap. Use them for trusted PRs only.

Standard: [`docs/standards/review.md`](../../docs/standards/review.md).
