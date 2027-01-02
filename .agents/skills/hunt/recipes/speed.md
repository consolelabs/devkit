# Recipe: speed

Goal: find and build the big performance wins in one app. Paste the block from [`../build-rules.md`](../build-rules.md) under the hunt prompt, in the same message.

## Hunt prompt

```text
My friend looked at this app and said there's a 10x+ performance win hiding in the runtime. Find it.

Use lots of subagents to hunt everywhere it could be: startup, rendering, network, database, memory, background work. Measure what happens today before you propose anything. No number, no theory.

When you're confident in one, give it its own agent and worktree to build the fix. Put the build rules below, word for word, in that agent's brief. Measure before and after on the same quiet machine with the same data. Test the bad conditions too: huge accounts, slow networks, old devices, a dropped connection.

File PRs for the wins you find. Label all of them "10WH (10x Win Hunt)" at the top of the description, with the before and after numbers right below.

When the PRs are made, keep a running rank of them by size of win and level of risk (high, medium and low for each).
```

## Nudge

```text
These are all impressive wins, but my friend said none of them are the one they found. Keep hunting. If any PRs aren't already at "low risk", tell the agent that owns them to fix the risks where possible. I want as many low risk, high win PRs as possible.
```
