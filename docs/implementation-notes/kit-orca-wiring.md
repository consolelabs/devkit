# Implementation notes: kit-orca-wiring

Deltas from `docs/design/kit-orca-unified-lifecycle.md` section 8, rows 2, 7 and 8.

- **Row 2: no `kit-spec-validate` adapter.** 1342 already renamed the command to `spec-critique` and left `commands/spec-validate.md` as an alias stub. An adapter for the stub would only point at the real one. The new adapter is `kit-spec-critique`.
- **Row 2: manifest third column.** Agent-file mode is an optional third column `agent` on a manifest row. Two-column rows stay commands, so no existing row changed.
- **Row 7 and 8: WORKFLOW edits go in the root `WORKFLOW.md`.** `docs/WORKFLOW.md` is in open PR 1338, so this branch does not touch it. The root file is the thin entry point; it now carries the strip-before-independent-check order and the template link. Mirroring both into `docs/WORKFLOW.md` is a follow-up after 1338 merges.
- **Row 7: `commands/execute.md` has a 30,000-byte cap** (`tests/test-whole-spec-dispatch.sh` T1) and sat at 29,986. Step 3b is a pointer to `/kit:ship` Step 7c, and about 400 bytes of explanatory prose in the lane re-check section were tightened to pay for it. The cap itself is unchanged.
- **Row 7: the hidden-check fixture is outside the repo.** It lives in `ops-toolkit/research/2026-12-18-deslop-unslop-survey/code-eval/`. One fresh run of the current `agents/slop-stripper.md` on sonnet against it is recorded in `docs/verification/kit-orca-wiring.md`.
- **Row 8: the template says `/kit:final-review`**, not `/kit:battery`: 1342 renamed it and left an alias stub.
- **Row 8: reviewer timing vs independent-check.** The review worker reviews when the PR opens (blockers in one pass, one fix round), but `record-review` still binds to the final head after CI is green, because a new commit voids an earlier pass.
- **Row 2: `tests/test-desc-parity.sh` assumed every adapter has a command.** It now falls back to `agents/<name>.md` when `commands/<name>.md` does not exist. The check is no weaker: an adapter with neither source still fails.
