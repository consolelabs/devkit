---
name: checks-go-stale-after-ci-rule-change
description: A green check only proves the rules that ran; after a CI rule or base script changes, old results are stale until a re-run.
---

CI runs the base copy of `pr-shape.sh`, `secret-scan.sh` and the workflow. A run that finished before a base commit changed one of them was judged by the old rules, and it stays green.

**Why:** merging on that result lands a PR the new rule might fail, and the failure shows up on the next PR that touches the same lines.

**How to apply:** after the base branch gains a commit that touches `.github/workflows/`, a gate script or `kit.toml`, run `gh pr update-branch <n>` or re-run the checks, then read the new result before you merge. Run `bash scripts/check.sh` locally first: it uses the rules of your checkout.
