# Owners

## Rule

- Every script and workflow has one owner (CI-05).
- An owner is a GitHub login (`@login`) or a named agent. An agent owner also names a sponsor: the human who answers for that agent.
- The owner keeps it working, reviews changes to it, and retires it.
- A PR that adds a script or a workflow adds its row in the same PR.
- `bash scripts/check-owners.sh` fails CI when a tracked file under `scripts/`, `.githooks/` or `.github/workflows/` has no row, or a row has no owner. Set every `@TODO` below to a real owner.

## Scripts

| Path | What it does | Owner | Sponsor |
|---|---|---|---|
| `scripts/agent-guard.sh` | Claude Code hook: block a bare gh pr merge, a push to main and a commit on main, and name the fix | @TODO | |
| `scripts/agent-lessons.sh` | Print the lesson index `.claude/memory/MEMORY.md` at session start | @TODO | |
| `scripts/doc-gate.sh` | Doc freshness gate of a PR: runs `repokit doc-check --changed` over the diff when a trusted repokit is on PATH, else skips | @TODO | |
| `scripts/doctor.sh` | Check this machine for git, bash, gh, the git hooks and their exec bit; `--fix` turns the hooks on | @TODO | |
| `scripts/go-cache.sh` | Locate, restore-prepare (deterministic mtimes and cold outage fallback), and trim GOCACHE on self-hosted CI runners | @TODO | |
| `scripts/test-lock.sh` | Atomic lock wrapper that serializes shared test runs on one machine: holder pid, command and start time, exit 75 when busy, `--wait`, stale reclaim only for a dead pid | @TODO | |
| `scripts/run-suites.sh` | Path-scoped test suite runner for `[[repo.suites]]` in `kit.toml`: matches changed non-doc paths, fails closed to all suites on unmatched paths, runs all suites on `--all` or `REPOKIT_ALL_SUITES=1` | @TODO | |
| `scripts/check-no-private-data.sh` | Fail when a tracked file holds a personal home path, personal email or optional denylist match | @TODO | |
| `scripts/check-no-tenant-leak.sh` | Older name of check-no-private-data.sh: prints a warning, then runs it | @TODO | |
| `scripts/check-owners.sh` | Fail when a script or workflow has no owner row | @TODO | |
| `scripts/check-features-sync.sh` | Keep `docs/FEATURES.md` true to the code, when the repo keeps one | @TODO | |
| `scripts/check.sh` | The one local check before a push: owners, PR shape, then your own commands | @TODO | |
| `scripts/negative-control.sh` | Negative control: run a test, apply a break, require red, restore, require green; prints the proof block | @TODO | |
| `scripts/negctl.sh` | Older name of negative-control.sh: prints a warning, then runs it | @TODO | |
| `scripts/pr-merge.sh` | Merge guard: squash-merge a PR only when it is green, not a draft and conflict-free; a PR that changes the harness needs a named head sha | @TODO | |
| `scripts/pr-shape.sh` | PR shape check: title, proof file and marker, board link, dashes, shellcheck, evidence links, changelog, proof index, rule mirror; runs in CI and by hand | @TODO | |
| `scripts/proof-index.sh` | Generate the verification proof index from `docs/verification/*.md` (`--out`, `--check`) so feature PRs never edit shared index lines | @TODO | |
| `scripts/secret-scan.sh` | Fail when a tracked file holds a secret value (a grep scanner) | @TODO | |
| `scripts/release-notes.sh` | Print the release notes of one CHANGELOG.md section, from the tagged lines | @TODO | |
| `scripts/team-digest.sh` | Print the daily digest: merged PRs, open PRs and issues, executing board rows | @TODO | |

## Git hooks

| Path | What it does | Owner | Sponsor |
|---|---|---|---|
| `.githooks/pre-commit` | Refuse a commit on the default branch | @TODO | |
| `.githooks/pre-push` | Run `scripts/check.sh --static` before a push | @TODO | |

## Workflows

| Path | What it does | Owner | Sponsor |
|---|---|---|---|
| `.github/workflows/repokit.yml` | Runs pr-shape, the doc freshness gate, the owners check and the secret scan on every PR, on self-hosted runners | @TODO | |
| `.github/workflows/repokit-docs.yml` | Reconciles roadmap rows with issue state and, when the doc precheck wakes, runs the doc-sync skill and opens the one chore/doc-sync PR, on self-hosted runners | @TODO | |
| `.github/workflows/test.yml` | Build and test every PR with the test cache on; test the default branch from scratch | @TODO | |
| `.github/workflows/regression.yml` | The scheduled regression run: the full uncached build and tests on the default branch every 3 hours when it moved and nightly, one issue per failing commit range | @TODO | |
