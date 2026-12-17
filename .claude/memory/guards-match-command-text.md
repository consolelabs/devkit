---
name: guards-match-command-text
description: A command guard reads the text of a command, not what it does, so it is a convenience and CI is the wall.
---

`agent-guard` splits the command line into parts and judges the first word of each, so `echo "gh pr merge"` passes and a command built from variables, or a script that runs git itself, is never seen.

**Why:** the hook gets a string, not a process. Any rule written against that string has a blind spot, and an agent that is blocked once may rephrase.

**How to apply:** test a guard rule with the exact text the agent will type, including the quoted, `bash -c` and `eval` forms. Never count a guard as the control: the PR checks and the merge guard catch what a text match misses, so keep them on.
