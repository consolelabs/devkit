---
name: pr-file-list-must-read-both-rename-sides
description: A file-level PR guard reads the REST files list with previous_filename, paginated, and fails closed at 3000 files.
metadata:
  type: project
---

`gh pr diff --name-only` prints only a rename's destination, so `git mv .kit.toml other` hides the protected path. Read `repos/{owner}/{repo}/pulls/<n>/files` with `gh api --paginate --jq '.[] | .filename, (.previous_filename // empty)'`. It returns at most 3000 files: refuse a list that long as unclassifiable. Never use `gh pr view --json files`: it caps at 100 and fails open. Pin the merge with `--match-head-commit` to the head read before the guards, or a later push lands unread.

**Why:** the `.kit.toml` auto-merge guard first matched key names in changed lines (bypassed by editing one entry line), then names from `gh pr diff` (bypassed by a rename, found by an Opus security review).

**How to apply:** copy `_pr_files` and `_pr_head` in `lib/goal/mega-merge.sh` for a new PR-level guard. Related: [[hook-stderr-dropped-on-exit-zero]].
