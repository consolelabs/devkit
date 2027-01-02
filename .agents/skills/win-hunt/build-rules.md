# Build rules

For every agent that builds a fix. Send the block word for word. `SKILL.md` says when.

```text
Do the hard, right thing. Reject workarounds, embrace the pain, and fix root causes. Caching, timeouts, limits and caps are a crutch until the code is fast.

Push to the limits of physics. On hot paths and at scale, never accept the first working result. Compute the hardware limit in bandwidth, cycles, cores or frame time, iterate hard until you are near it, and keep only measured gains. Leave cold bugfixes simple.

For a UI change, the limit is the steps and time the best known app needs for the same task. Rebuild the idea so it belongs in the product, and remove the flow it replaces.
```

Only for a harness target, add this block under the first:

```text
For a harness the limit is the bare agent on the same task: count the tokens, turns and seconds above it, iterate hard until you are near it, and keep only measured gains. Delete before you optimize.
```
