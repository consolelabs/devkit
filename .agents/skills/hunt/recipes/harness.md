# Recipe: harness

Goal: cut what an agent harness (a rules and hooks kit, a skill pack) costs per finished task, and keep the quality. Its user is an AI agent, so command speed is not the measure. Paste both blocks from [`../build-rules.md`](../build-rules.md) under the hunt prompt, in the same message.

## Hunt prompt

```text
My friend works with this harness every day. They said there's a 10x+ win hiding in it: something it does on every task that costs a fortune and earns almost nothing. They would not tell me what. Find it.

This is a harness, not an app. Its user is an AI agent, and its product is finished, correct work. So do not hunt for faster commands first. Hunt for what the harness costs the agent, and what it gives back.

Measure what happens today before you propose anything. Take a small set of real tasks: a one-line fix, a bug with a failing test, a small feature, and a docs change. Run each one twice or more with the bare agent and with the full harness, same model, same starting commit. Record for each run:
- tokens, and how many of them are harness text the agent had to read
- time from start to finished, and how much of it is hooks, gates and waiting
- turns, tool calls, blocked calls and retries
- did it pass, and how good is the result, judged by a fresh agent that does not know which run is which
- how many times it needed the human

The bare agent is the floor. Every part of the harness has to earn its distance from that floor. No number, no theory.

Use lots of subagents to hunt everywhere: text loaded at the start of a session, skill and agent descriptions, hooks on every tool call, gates that block and what the agent does next, rules that are said twice or fight each other, review rounds, verifiers that run the same tests again, subagents that read everything from zero, context lost when a chat is cut short, and parts that never fire.

For each suspect, turn that one part off and run the same tasks again. Then plant real faults (a broken edge case, a leaked test key, a weakened test, a wrong claim in the docs) and count how many get caught with it and without it. A part that is slow but catches faults needs a faster way to catch them. A part that catches nothing should go.

When you're confident in one, give it its own agent and worktree to build the fix. Put the build rules below, word for word, in that agent's brief. Show before and after on the same tasks. Test the bad conditions too: a huge repo, a very long session, many agents at once, a weaker model, a fresh machine with nothing set up.

File draft PRs for the wins you find. Label all of them "10WH (10x Win Hunt)" at the top of the description, with the before and after numbers right below.

Keep a running rank of them by size of win and level of risk (high, medium and low for each). A win that lowers the pass rate or the faults caught is not a win.
```

## Nudge

```text
These are all impressive wins, but my friend said none of them is the one they found. Keep hunting. Look at what runs on every single task, and at what everybody assumes is needed. If any PR isn't already at "low risk", tell the agent that owns it to fix the risk where possible. I want as many low risk, high win PRs as possible.
```
