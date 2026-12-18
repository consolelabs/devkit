# Implementation notes: kit-orca-wiring

Deltas from `docs/design/kit-orca-unified-lifecycle.md` section 8, rows 2, 7 and 8.

- **Row 2: no `kit-spec-validate` adapter.** 1342 already renamed the command to `spec-critique` and left `commands/spec-validate.md` as an alias stub. An adapter for the stub would only point at the real one. The new adapter is `kit-spec-critique`.
- **Row 2: manifest third column.** Agent-file mode is an optional third column `agent` on a manifest row. Two-column rows stay commands, so no existing row changed.
- **Row 7 and 8: WORKFLOW edits go in the root `WORKFLOW.md`.** `docs/WORKFLOW.md` is in open PR 1338, so this branch does not touch it. The root file is the thin entry point; it now carries the strip-before-independent-check order and the template link. Mirroring both into `docs/WORKFLOW.md` is a follow-up after 1338 merges.
