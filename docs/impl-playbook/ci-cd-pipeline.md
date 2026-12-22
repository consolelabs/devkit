# CI/CD pipeline: the deploy-pipeline formula

Distills an internal app's memo publish pipeline (measured 110s to 78s, 2026-08-19) plus the expand/contract migration rule and GitHub's Actions hardening guide. Each pattern earned its place by a real failure or a measured win; the source column names the proof.

## The formula, in build order

1. **Path-filter the trigger.** A run that starts is the most expensive no-op. Filter at the `on:` block so an irrelevant push never boots a runner.
2. **Guard before work.** Fail on missing env vars first (`require_env`). Read secrets capture-first into variables, mask each value, export once. An auth failure then fails in seconds, not after the build.
3. **Gate sub-deploys on the push range.** In a monorepo, diff `event.before..sha` against each deployable's paths plus its deps. Skip the deploy whose inputs did not change. Every uncertain answer (force push, missing base sha, manual dispatch) must fall back to deploying. The skip can then only ever be a correct no-op.
4. **Order generators as a staged DAG, parallel inside each stage.** Write the dependency reason as a comment on the stage list. An unstated dependency becomes a silent ENOENT that ships bad output (the directory-tree bug shipped for weeks).
5. **Carry caches on the runner, not the cloud.** On a self-hosted runner, a persistent local dir for the compiler cache and the package store beats a cloud-cache tarball round trip (~40s saved per run).
6. **Parallelize the deploy tail.** Independent jobs (static assets, object storage, data plane) run as background jobs with collected exit codes. The tail costs max(job) instead of sum(job).
7. **Migrations apply before code deploys.** Fail-closed code that needs a new table must never reach production before the table exists. Expand/contract is the general form.
8. **Write deltas, not snapshots.** Hash-gate data-plane writes (seed only changed rows). Content-hash asset uploads come free from the platform (wrangler manifests); do not rebuild that layer.
9. **Retry only idempotent network calls.** Three attempts with backoff on puts and deploys. Never retry a step whose repeat changes state.
10. **Sweep hazards by property, not by name.** Oversize files get dropped by a size test. A filename list rots on the next addition.

## PR checks for a monorepo with many agent PRs

The formula above is for deploys. This part is for the checks of a pull request. Measured on a private Go and TypeScript monorepo on a small self-hosted pool, 2026-12-22, medians of 13 PR runs before and 9 after: push to all green 166 to 13 minutes, machine time 38 to 12 minutes, wait for a runner 124 to 7 minutes (part of the shorter wait comes from a cleared queue).

1. **Measure first.** Split queue wait, setup, build and test time per job. Here the queue was the problem: every PR ran every suite.
2. **Run only the tests a PR can break.** A planner reads the package graph and the files that tests open, then answers full, part or nothing for each suite. Every doubt ends in full: the CI or the planner itself changed, no merge base, no answer.
3. **Main runs every suite, and only a push run on main opens a deploy.** A partial PR run never counts for the deploy gate.
4. **Cancel old runs on a PR, never a running one on main.** Set `cancel-in-progress: ${{ github.event_name == 'pull_request' }}` with one group for main. A waiting main run gives way to the newest, a running one finishes.
5. **Quick checks first.** Vet and type checks run before any test. A draft runs only these and ends red, so a draft never looks tested.
6. **Fix the slow tests, not only the pool.** Build the test database in one batch with the final schema, call the local server directly instead of through a proxy, and look for tests that sleep.
7. **Prove the selection.** Plant bugs in shared code, test data and test helpers. The right suite must turn red each time.
8. **Measure a cache on the real runner, and drop it when it loses.** A shared build cache over the network made compile steps slower here: 18 s against 3 s for one small tool. Compare the same machine, since a faster CPU can look like a cache win.
9. **Limit open work.** At most 3 open PRs in a stack, and no new feature while about 15 PRs are open. Land many approved PRs as one batch with one full run.

## Cross-cutting rules

- **The script is runner-agnostic.** Every knob is an env var. No CI expressions inside the script. Any machine with the toolchain can run it by hand, which is also how you debug it.
- **Heuristic guards fail open, correctness guards fail closed.** A "previous run was green" check proceeds when the API errors. A migrations check never does.
- **Under `set -euo pipefail`, a `grep` with no matches kills the pipeline it sits in.** Wrap classification greps as `{ grep ... || true; }`. This exact bug failed six reaper runs before its message could print.
- **Cleanup jobs race their producers.** A close-triggered reaper can run while the preview job it cleans up after is still uploading. Design the periodic sweep as the recovery path, and make raced orphans inert (no crons, no bindings) so the race costs nothing.
- **`gh pr merge --auto` merges the head armed at that moment.** Commits pushed after arming orphan silently. Verify landed changes by content in `origin/main`, not by PR state.

## Sources

- the consumer app's `docs/verification/memo-deploy-dag.md` and `preview-cron-guard.md` (the measured runs, the negative controls, the reaper race evidence)
- the consumer app's `apps/memo/scripts/build-and-deploy.sh` (the reference implementation of 1, 2, 5, 6, 7, 8, 9, 10)
- [ParallelChange / expand-contract (Martin Fowler site)](https://martinfowler.com/bliki/ParallelChange.html)
- [Security hardening for GitHub Actions](https://docs.github.com/en/actions/security-for-github-actions/security-guides/security-hardening-for-github-actions) (untrusted input via env vars, least-privilege permissions)

Verified: 2026-08-19 (deploy formula), 2026-12-22 (PR checks).
