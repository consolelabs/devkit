# Recipe: habits

Goal: shorten the time from the owner's first message about an idea to that idea live in production.

Fill in `[CHAT LOG FOLDERS]`. This recipe uses no friend line: habits have no benchmark that would expose an invented win.

## Hunt prompt

```text
Work as if a 10x cut in the time from my first message about an idea to that idea live in production is hiding in my chat logs. Hunt until you find it, or until the numbers show it is not there.

Read [CHAT LOG FOLDERS], the task list, the pull requests and the deploys. Skip private chats. Never copy a secret into a report.

Measure first, with scripts. Only the few dozen worst sessions get read by AI. Split the time of each shipped idea into: agent working, waiting for me, waiting for review or CI, waiting for quota or a machine, redoing work, idle. Give me the median and the slowest 10%. No number, no theory.

Then find the floor: only the steps that must happen one after another, each at the best speed we have already seen. Rank the causes by hours lost above that floor.

Use lots of subagents in parallel, one per area: prompts and changes of direction, decisions waiting on me, repeated corrections, failed commands and retries, review rounds, context lost between chats, too much open at once, the wrong model for the job.

For each finding, give me: a count, the hours lost, three real examples with links, and the strongest case against it. Have a fresh agent try to disprove each one. Drop what does not survive.

End with at most 5 changes, ranked by hours saved, effort and risk. Mark each one "my habit" or "the system".

Do not build anything yet. I pick first. For what I pick, build a script or hook first, a skill second, a written rule last. Trial it for two weeks against the baseline, and keep only what moved the number.
```

## Nudge

Send this only while most of the lost hours are still unexplained. Once the findings explain most of them, stop and let the owner pick.

```text
Good findings, but none of them explains most of the lost hours, so the big one is still out there. Keep hunting: list what you have not read yet and go there next. If any change is not already low risk, fix the risk where possible.
```
