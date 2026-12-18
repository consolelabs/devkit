# AGENTS.md

Single home of rules. The reasons live in `docs/team/TEAM-WORKFLOW.md`; how to start is in `CONTRIBUTING.md`; terms are in `LICENSE`. Cursor rules `.cursor/rules/repokit.mdc` are rendered from this file by `repokit init`: edit only `AGENTS.md`, then re-run `repokit init` (BLD-01, BLD-08, BLD-09, REL-05).

## Commands

Run `bash scripts/check.sh` before every push (VER-01). Fill this table with this repo's commands and mirror each one in `scripts/check.sh`. Enable git hooks once per clone: `bash scripts/doctor.sh --fix` (BLD-07).

| Area | Run | When |
|---|---|---|
| Build | | |
| Test | | |
| Lint | | |

## Branch, commit, and PR shape

- Never commit on or push to the default branch (BLD-03); use a branch `<type>/<short-slug>` in your fork or this repo (`agent-guard.sh` and `.githooks/` enforce this).
- PR title: conventional commit `type(scope): subject`, <=72 chars (MRG-02). Use `.github/pull_request_template.md` sections: What, Demo, Proof, Bookkeeping (MRG-01).
- No em/en dashes (U+2014/U+2013) in added lines.
- Work comes from GitHub issues made with the Task form `.github/ISSUE_TEMPLATE/task.yml` (PLAN-01). Link work (PLAN-04): `Closes #<n>` or `no-board-row: <reason, 10+ chars>`.
- Non-doc changes require one proof file `docs/verification/<slug>.md` (VER-02, VER-03, VER-06) with `Exit:`, `Output:` followed by a non-empty output line, `Verdict: RED`, and `"negative control"` (generate via `bash scripts/negctl.sh "<test cmd>" "<break cmd>"`), or body line `no-proof: <reason, 10+ chars>` for no-behavior changes (VER-05). Keep evidence in the PR, never on an evidence branch (VER-04).
- Feature and fix PRs never edit `CHANGELOG.md`; a user-facing change adds a fragment `changelog.d/<issue-or-slug>.md` of tagged bullets (`- tag: summary`). Only a release PR edits `CHANGELOG.md` (REL-01, REL-02).
- `bash scripts/secret-scan.sh` and `bash scripts/check-no-tenant-leak.sh` run on every PR (BLD-06); mark false positives inline with `secret-scan: allow <reason>`.

## Merge and protected paths

- Only a maintainer merges (`maintainers` in `kit.toml`), with `bash scripts/pr-merge.sh [--wait] <n>` (MRG-03); harness paths add `--allow-harness-change=<head sha>` (MRG-06). The default branch is protected with `pr-checks` required (MRG-05; the old `pr-shape` still reports during the transition); an outside PR merges only after maintainer approval.
- A protected path is a one-way door: a change that is hard to undo. A change to one needs body line `Protected path: <name>. Second approver: #<login>` and head approval by that maintainer (MRG-04); a sole-maintainer repo (one login in `maintainers`) needs no second-approver line. The older line `One-way door: <name>. Second yes: #<login>` still counts. List the paths here and in `kit.toml` `protected_paths` (the older `door_paths` still loads).

| Door | Paths | Second yes |
|---|---|---|
| | | |

## CI

- Every PR runs `pr-checks` in `.github/workflows/repokit.yml` on `pull_request_target` (CI-01): a fork PR is checked by the base branch's scripts; its code never runs.
- Each stack (`go.mod`, `package.json` with tests, `Cargo.toml`, `pyproject.toml`, `*.xcodeproj`) has a CI job that runs its tests (CI-03), on GitHub-hosted runners only: a fork PR never reaches owned hardware (CI-09).
- Every script/workflow needs an owner row in `docs/team/OWNERS.md` (`bash scripts/check-owners.sh`, CI-05).

## Skills, docs, and lessons

- Project skills in `.claude/skills/`: `ship-pr`, `write-proof`, `ui-change`, `repokit-adopt`, `repokit-check` (BLD-05).
- Lessons index: `.claude/memory/MEMORY.md` printed at session start by `scripts/agent-lessons.sh` (BLD-04).
- Repo docs: `docs/SYSTEM-DESIGN.md` (DSN-01), `docs/product/design/guideline.md` with UI code (DSN-02), `docs/team/release.md` (REL-04).

## Never

- Never commit secrets, keys, or tokens. Stop and ask a maintainer before anything touching access.
- Never add a step to `.github/workflows/repokit.yml` that runs a file from a PR head.
- Never restart or reconfigure a shared machine or service; stop at the first authentication failure and report.
- Run long background work as one script with an explicit shell, start and end lines per step, and a time limit; if a build tool sits at 0% CPU for several minutes, stop and report instead of retrying.
