# WORKFLOW.md: the cycle, the lanes, the gates

> Agent-facing contract. Read after CLAUDE.md. It names the lifecycle, routes
> work by risk, and points at the guardrail that enforces each boundary.
> It suggests and routes; it does not block. The four hard stops, where an
> autonomous run stops for a human, are the safety-gate hook, the push-to-main
> blocker, the anti-rationalization Stop hook, and the verification pipeline.
> The rules code blocks on, each with a proving test, are listed in `docs/reference/hard-rules.tsv`.

## Required reading
`AGENTS.md` is the front door and owns the read-order; it is the single source.
Read `AGENTS.md` zone 1 ("Read in this order") for the full ordered list, then
return here.

**Full content:** [`docs/WORKFLOW.md`](docs/WORKFLOW.md) -- the phase cycle, the
V-model lens, the lane×phase depth matrix (lanes: `tiny` / `small` / `normal` / `full` /
`bug` / `backfill`; phases: grill, think, spec, spec-critique, test-plan,
execute, review, docs, ship, retro), gate ledger + ship enforcement, the
understanding axis, mega-goal delegate execution, and the flow/loop ASCII
reference all live there. If you grepped THIS file for a lane or phase and
landed here: the matrix you want is in `docs/WORKFLOW.md`, one hop, no further. This root file is a thin entry point kept short so a
newcomer isn't buried on arrival; every code/test reader in this repo resolves
the bulk at `docs/WORKFLOW.md` directly (SPEC-185).

## Order before the PR

Normal and full lanes. Strip before independent-check. Every step that edits code runs before the cross-family check, because a new commit voids an earlier pass on an older SHA.

```
build commits (/kit:execute) -> kit:slop-stripper -> battery (size gate) -> push + PR
   -> CI (greenlight on red) -> independent-check on the exact head -> wrap
```

`/kit:execute` Step 3b and `/kit:ship` Step 7c run the strip. The order, with who runs each layer, is in `docs/design/kit-orca-unified-lifecycle.md` section 5.

## Worker specs

A bot or a person who hands a build to a worker (an Orca worker on any agent, or a headless run) pastes the kit lines from [`docs/reference/worker-spec-template.md`](docs/reference/worker-spec-template.md) instead of restating the method. It holds the shared head, the Claude and non-Claude builder steps, the review worker, and the `wrap` verb list.

## The learning boundary

This kit owns the process plane; `learning-kit` fills the `wrap.after` seam and `context-kit` fills `knowledge.root` (split decision: ADR-0036; the kit-boundary one-liner is in `AGENTS.md` and the full ownership table is in `docs/reference/architecture.md`).

