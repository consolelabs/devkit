# Recipe: oss-audit

Goal: find what an open source app does better than the owner's product, and which parts are worth taking.

Fill in `[OSS APP]`, `[MY PRODUCT]`, `[OSS REPO URL]` and `[MY REPO]`.

## Hunt prompt

```text
My friend uses both [OSS APP] and [MY PRODUCT] every day. They said [OSS APP] has one workflow that makes ours feel broken, plus a few features we would be stupid not to take. They would not tell me which. Find them.

Theirs: [OSS REPO URL]. Ours: [MY REPO].

Run both apps in a VM with test data and no real keys. Use them like a real user before you read the code. A README claim is not a feature until you have seen it work.

Use lots of subagents to hunt everywhere: first run, the main daily task, navigation, search, keyboard use, empty and error states, settings, mobile, speed, import and export, and the small details people only notice after a week. Have one read their issues, discussions and changelog for what users love, hate and ask for, and what the team removed.

Do the same real tasks in both apps. Record steps, clicks, time, and where you got stuck. No side-by-side proof, no pick.

For each pick, give me: screenshots of theirs and ours for the same task; the user problem it solves and why their way works better; how it is built, with links to the code; what it would take in our codebase and what it would break or make more complex; the strongest reason not to take it; and Take, Adapt or Skip.

Check the license before suggesting we reuse any code. If it does not fit ours, take the idea only.

Have a fresh agent try to knock down every Take. Then keep a running rank by user value, effort and risk (high, medium and low for each). Also list what we already do better, so we do not lose it.

Do not build anything yet. I pick first.
```

## Nudge

```text
These are all good picks, but my friend said none of them is the one they meant. Keep hunting. Go to the screens and flows you have not used yet, and do a full day of real work in their app. If a Take is not already low risk, find a smaller version that keeps most of the value. I want as many high value, low risk picks as possible.
```
