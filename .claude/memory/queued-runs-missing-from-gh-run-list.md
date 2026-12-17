---
name: queued-runs-missing-from-gh-run-list
description: A run waiting for a runner can be absent from a default gh run list, so no result does not mean green.
---

`gh run list` shows the newest 20 runs and takes the filters you give it. A run that is queued or waiting for a runner, or sits on another branch, may not appear, and a PR with no check reported yet is not a passing PR.

**Why:** a person reads an empty list as "nothing running" and merges before the gate has run.

**How to apply:** list with `gh run list --branch <branch> --status queued --limit 50` (and `--status in_progress`), or read `gh pr checks <n>`. Treat a missing required check as pending, and wait or re-request it. `scripts/pr-merge.sh --wait` does this for you.
