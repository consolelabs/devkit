---
name: no-prose
description: Audit agent-facing markdown by bytes, replace enforceable prose with checks and negative controls, and run optional blinded A/B/C ablation.
disable-model-invocation: false
---

# No-prose audit

Delete prose before tuning prose. Replace enforceable claims with checks and negative controls, then delete the old prose.

```text
Agent markdown -> 1. Inventory bytes + classify each claim
  [A] Restates code/check -> Delete at once
  [B] Enforceable         -> Write check + RED control -> Delete prose
  [C] Irreducible policy  -> Optional A/B/C eval       -> Keep or Delete
```

## Steps

1. **Inventory and classify per claim.**
   Measure bytes across `AGENTS.md`, `CLAUDE.md`, `skills/`, `commands/`, and `templates/rules/`. Tag each claim `[A]` restates code/check, `[B]` mechanically enforceable, or `[C]` irreducible policy/judgment.

2. **Enforce first, then delete dead prose.**
   Delete `[A]` at once. Turn `[B]` into a bash/type/test check with a failing negative control, then delete the replaced prose (never keep both). Keep operational and security guardrails until enforcing code passes.

3. **Blinded A/B/C ablation (optional, for surviving `[C]`).**
   Pre-register the prune bar. Run isolated A/B/C replicates, check raw transcripts for real reads and leaks, and grade blinded diffs.

4. **Prune and encode.**
   Delete anything missing the bar. Encode recurring replicate failures as tests or lints, never new prose.
