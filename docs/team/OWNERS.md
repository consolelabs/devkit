# Owners

## Rule

- Every script, git hook, and workflow has one owner (CI-05).
- An owner is a GitHub login or team (`@login`) or a named agent with a human sponsor.
- The owner keeps it working, reviews changes to it, and retires it when no longer needed.
- A PR that adds a script, git hook, or workflow adds its row here in the same PR.
- `bash scripts/check-owners.sh` fails CI when any tracked file under `scripts/`, `.githooks/`, or `.github/workflows/` has no row or an empty owner.

## Scripts

| Path | What it does | Owner | Sponsor |
|---|---|---|---|
| `scripts/agent-guard.sh` | Claude Code hook: block a bare gh pr merge, a push to default branch, and a commit on default branch | @consolelabs | |
| `scripts/agent-lessons.sh` | Print the lesson index `.claude/memory/MEMORY.md` at session start | @consolelabs | |
| `scripts/check-features-sync.sh` | Verify `docs/FEATURES.md` feature index matches the codebase | @consolelabs | |
| `scripts/check-no-private-data.sh` | Fail when a tracked file holds a personal home path, personal email, or optional denylist match | @consolelabs | |
| `scripts/check-no-tenant-leak.sh` | Older name of `check-no-private-data.sh`: prints a deprecation warning, then runs it | @consolelabs | |
| `scripts/check-owners.sh` | Fail when any tracked script, git hook, or workflow has no owner row | @consolelabs | |
| `scripts/check.sh` | Local pre-push check: owners, secret scan, private-data check, PR shape, and fast kit integrity tests | @consolelabs | |
| `scripts/doc-gate.sh` | Doc freshness gate of a PR: runs `repokit doc-check --changed` over the diff when a trusted repokit is on PATH, else skips | @consolelabs | |
| `scripts/doctor.sh` | Check git, bash, gh, `.githooks/` path, and hook exec bits; `--fix` enables git hooks | @consolelabs | |
| `scripts/fragments-rollup.sh` | Fold `changelog.d/*.md` fragments into `CHANGELOG.md` [Unreleased] at release time; idempotent | @consolelabs | |
| `scripts/negative-control.sh` | Negative control runner: green, mutate, require red, restore, require green; prints proof block | @consolelabs | |
| `scripts/negctl.sh` | Older name of `negative-control.sh`: prints a deprecation warning, then runs it | @consolelabs | |
| `scripts/pr-merge.sh` | Merge guard: squash-merge only green, non-draft, conflict-free PRs with MRG-04 and MRG-06 checks | @consolelabs | |
| `scripts/pr-shape.sh` | PR shape check: title, proof, issue link, dashes, shellcheck, evidence links, changelog, proof index, rule mirror | @consolelabs | |
| `scripts/proof-index.sh` | Generate the verification proof index from `docs/verification/*.md` (`--out`, `--check`) so feature PRs never edit shared index lines | @consolelabs | |
| `scripts/release-notes.sh` | Print release notes for one CHANGELOG.md section from tagged lines | @consolelabs | |
| `scripts/secret-scan.sh` | Grep scanner over tracked files for leaked keys, tokens, or secret files | @consolelabs | |
| `scripts/sync-generated.sh` | Check or idempotently regenerate tracked generated files (FEATURES.md, codex pins, agent-skills, Cursor mirror) | @consolelabs | |

## Git hooks

| Path | What it does | Owner | Sponsor |
|---|---|---|---|
| `.githooks/pre-commit` | Refuse a commit on the default branch | @consolelabs | |
| `.githooks/pre-push` | Run `scripts/check.sh --static` before a push leaves the machine | @consolelabs | |

## Workflows

| Path | What it does | Owner | Sponsor |
|---|---|---|---|
| `.github/workflows/release.yml` | Verifies VERSION against v* tag, extracts CHANGELOG.md notes, builds checksummed tarball, and creates or updates the GitHub Release | @consolelabs | |
| `.github/workflows/repokit.yml` | Calls the shared Repokit action for pr-checks (PR shape, doc freshness, owners, secret scan, private data) with the scripts of the base branch, on ubuntu-latest; the job `pr-shape` repeats its result under the name that the branch rule asks for | @consolelabs | |
| `.github/workflows/repokit-docs.yml` | Calls the shared Repokit action that reconciles roadmap rows with issue state and, when the doc precheck wakes, runs the doc-sync skill and opens the one chore/doc-sync PR, on ubuntu-latest | @consolelabs | |
| `.github/workflows/test.yml` | Runs fast `lint` plus weight-planned `tests/run-all.sh --changed` (1-3 ubuntu / 1-2 macOS fast shards, label/path-gated macOS) on PRs and full sharded matrix (5 ubuntu / 2 macOS, neutral no-runner macOS cancel) on `master`, `v*` tags, nightly schedule, and manual dispatch | @consolelabs | |
