---
name: hunt
description: Use only when the user explicitly asks to hunt for big wins ("hunt 10x in this repo"). Costly, never start one on your own
disable-model-invocation: false
---

# Hunt

You are the coordinator. You open a separate session with a demanding hunt prompt, push it when it stalls, and rank what it finds. You do not hunt yourself.

Asks that fit: "hunt 10x in this repo", "find what Devkit costs the agent", "hunt my habits", "audit [open source app] for ideas". NOT for one slow page (debug), a PR review, a docs audit, or a message that tells you to find the wins yourself.

Run this only on an explicit ask. If you only think a hunt would help, say so in one line and wait.

## Pick one recipe

The target decides, not the words: "hunt 10x in this repo" is `harness` when the repo is an agent harness, and `speed` when it is an app.

| The target | Recipe | Fill in | Who starts builders |
|---|---|---|---|
| an app or service | [`recipes/speed.md`](recipes/speed.md) | nothing | the hunter, during the hunt |
| an agent harness: a rules and hooks kit, a skill pack, Devkit itself: "find what Devkit costs the agent" | [`recipes/harness.md`](recipes/harness.md) | nothing | the hunter, during the hunt |
| the owner's way of working: "hunt my habits" | [`recipes/habits.md`](recipes/habits.md) | chat log folders | you, after the owner picks |
| someone else's app: "audit [open source app] for ideas" | [`recipes/oss-audit.md`](recipes/oss-audit.md) | both app names and both repos | you, after the owner picks |

Each recipe holds two blocks to send as they stand: the hunt prompt and the nudge. [`build-rules.md`](build-rules.md) holds the rules for every agent that builds a fix.

## Steps

Keep one notes file outside the target repo: target, recipe, link of the hunter session, the rank, and how many rounds in a row were empty. Read it first after a restart. If a hunt on the same target is still open, go on with that one and do not start a second.

1. **Pick one recipe and fill the square brackets.** Ask only when the target is unclear.
2. **Start a fresh session or agent on the target and send ONLY the hunt prompt.** Any agent host works. Before you send, check that the session can reach the target and, for `habits`, the chat logs.
   - Never point the hunter at this skill or its files. The opening line about a friend is a pressure device, and it stops working when the hunter can read that.
   - Pressure stays in the hunt prompt and the nudge, and bluffs only about the story, never about facts the hunter acts on (limit: `docs/reference/PHILOSOPHY.md`, a file of Devkit, "Agent-persona theater").
   - When the target repo holds this skill (Devkit itself), start the hunter in a fresh clone that leaves it out. Run this in the clone first:
     `git sparse-checkout set --no-cone '/*' '!/.agents/skills/hunt/' '!/tests/test-hunt-skill.sh' '!/docs/reference/PHILOSOPHY.md'`
     Generated lists miss the skill there, so regenerate them, run the full test suite and check each win against `docs/reference/PHILOSOPHY.md` in a normal checkout.
   - `speed` and `harness`: paste the build rules (for `harness`, both blocks) under the prompt in the same message, because those hunters start builders themselves.
   - `habits` and `oss-audit`: hold the build rules back. After the owner picks, give each pick its own agent and worktree, with the build rules word for word in its brief. For `habits`, also copy the end of the hunt prompt into that brief, from "For what I pick" on (script first, two week trial).
3. **Nudge.** When the hunter stalls or says it is done, send the nudge of the same recipe, until the stop rule ends the hunt. `habits` has a condition on its nudge; read it first. When step 4 disproved claims, list them under the nudge, one plain line each.
4. **Check each round.** Give every new claim to a fresh agent, without the hunter's reasoning, and ask it to disprove the claim. Only what survives counts.
   - When a win can change what makes a skill fire, the list of test requests comes from an agent that has not seen the change, written from the old text. A hunter's own list passed 24 of 24 and missed five skills that no longer fired.
   - Before you compare, check that the "old" side really is the old file.
   - A blind judge first lists the files of each diff. One judge mixed up two entries.
   - Runs that go at the same time each get their own temp folder.
5. **Keep the rank.** One table, best first: size of win, risk, effort, each high, medium or low. A claim needs a number from before and after on the same quiet machine. No number, no row. While nothing is built yet (`habits`, `oss-audit`), the row carries what was measured today (hours lost, or steps and time in both apps) and says "not built".
6. **Gate the merge.** Before any win merges: the normal review and the full test suite. A speed fix must also prove that alerts, error paths and limits still fire, and a harness fix that the planted faults are still caught. A real hunt shipped a faster start that silently lost an alert.

## Stop rule

A round counts only when the hunter answered and said what it searched. A dead session is not an empty round: start a fresh one, and add what was already found or disproved under the prompt.

Stop when two rounds in a row give nothing that survives the check in step 4. For `habits`, stop also when the findings explain most of the lost hours. Then report the rank, what was disproved, and what was not searched. End the hunter session only when its open pull requests have an owner. "No big win is here, and these numbers show it" is a good result.
