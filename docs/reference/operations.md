# Operations: testing, CI, scheduler and dependencies

What a maintainer or operator runs around the kit: the test runner, the CI rules, the weekly scheduler, the external tools it expects, and the optional codebase index. Debug mode and hook logs are in [`hooks.md`](hooks.md); recovery steps are in the [troubleshooting section of the manual](../MANUAL.md#troubleshooting-and-recovery).

## Testing

`bash tests/run-all.sh` with no argument runs only the suites the diff touches, plus the always-on tree-wide lints (kit-contract, config-registry, no-personal-paths, no-scattered-ids, boundary-lint), about 1 to 2 minutes on a Mac. `test-meta` (about 200 seconds) joins only when the diff touches a path it reads (`meta_input` in `bin/test-affected`). `--all` is the full glob, 13 to 15 minutes, for CI and the nightly job only: it refuses (exit 64) unless `CI` is set or `KIT_RUN_ALL=1`. Any other mode or flag is refused (exit 64, a usage line on stderr) before the host lock is taken and before any suite starts; `--help` and `-h` print the usage and exit 0. A run that starts two or more suites (`tests/run-all.sh`, `bin/test-affected`) first takes the host lock, `$HOME/.local/state/mini-suite.lock` (`KIT_SUITE_LOCK=<path>` moves it), then waits while the 1-minute load is 30 or more or, on macOS, free swap is under 4 GB (`KIT_SUITE_MAX_LOAD`, `KIT_SUITE_MIN_SWAP_GB`; the swap check applies once the swap file is 4 GB or larger). It polls every 30 s, prints one wait line a minute, and gives up after `KIT_TEST_LOCK_WAIT` seconds (default 1800) with exit 75. A one-suite run takes nothing. `KIT_SUITE_LOCK=off` skips the lock and the gate; `CI` skips them by default; the old `KIT_TEST_LOCK=0` no longer does. `RUN_ALL_JOBS` defaults to `auto` on macOS and `1` on Linux. `RUN_ALL_JOBS` (and `TEST_AFFECTED_JOBS`) cap one run only; every suite worker also takes a slot of a host-wide semaphore (`tests/lib/host-slots.sh`), so concurrent runs from several worktrees cannot add up. `KIT_TEST_HOST_SLOTS=<n>` sets the slot count (default cores / 2, minimum 2, `0` turns the gate off) and `KIT_TEST_SLOT_DIR=<dir>` moves the slots (default `dwarves-kit-test-slots` under the per-user temp dir from `getconf DARWIN_USER_TEMP_DIR`, else `${TMPDIR:-/tmp}`, so a sandboxed session with its own `TMPDIR` still shares the gate). The inner loop is `bin/test-affected` after each edit: it runs only the suites that name a changed file and caches each PASS. Run `bash tests/run-all.sh --changed` once, right before opening the PR: it adds the always-on lints, and CI runs the same command again. Both share one cache key per suite, so a suite `bin/test-affected` already passed is a cache hit there. Each always-on lint keys its cache on the files its `# scans:` header names (the whole tree without one), so an edit outside them keeps it cached. Single suites still run on their own: `bash tests/test-hooks.sh` covers hook behavior, `bash tests/test-meta.sh` covers structural integrity (manifests, frontmatter, cross-links), and `KIT_RUN_ALL=1 bash tests/run-all.sh --all` runs the full CI glob locally (use plain `bash tests/run-all.sh` during development for the diff-scoped suites plus always-on lints).

## CI

`.github/workflows/test.yml` runs on every pull request (`opened`, `synchronize`, `reopened`, `ready_for_review`, `labeled`), on every push to `master`, on `v*` release tags, on a nightly schedule (`0 21 * * *` UTC / 04:00 ICT daily), and on manual `workflow_dispatch`. On every run, `changes` detects docs-only PRs (skipping `plan` and the matrix while keeping `lint` and always-on lints) and `lint` runs static checks and structural guards on `ubuntu-latest` in parallel with `plan` (`tests/lib/ci-plan.sh`). On a pull request, `plan` sums recorded suite seconds from `tests/run-all.timings` (default `10s` if unlisted) for the suites selected by `tests/run-all.sh --changed <base>`: `<= 180s` runs `test-fast` in 1 shard, `181..400s` in 2 shards, `401..600s` in 3 shards (capped at 2 on macOS), and `> 600s` (or planning failure) falls back to the full sharded matrix (5 shards on `ubuntu-latest`, 2 shards on `macos-latest`). Draft PRs and PRs touching no macOS-sensitive path without the `macos` label run `ubuntu-latest` only; labelled/macOS-path PRs, pushes to `master`, `v*` tags, nightly schedule runs, and manual dispatches run both `ubuntu-latest` and `macos-latest`. Concurrency cancels superseded runs of the same PR without cancelling pushes to `master`, tags, scheduled runs, or manual dispatches. `test (summary)` (`tests/lib/ci-summary.sh`) gates `lint` plus the selected test lane and treats a macOS shard cancelled before runner assignment (`runner_id` null/0, `runner_name` empty, zero steps) as neutral while failing closed on real macOS failures, post-runner cancels, timeouts, or any ubuntu failure. Three `tests/run-all.sh` rules trim shard work: a Linux `--shard` run skips the suites the `lint` job lists (that job runs them on every event; macOS shards keep them for the real bash 3.2 run); under `--all` on a pull request or branch push, a suite with a `# nightly:` header (the ceremony mutation suites) runs only when the change touches it or its `# scans:` paths, and always on schedule, tag and dispatch runs; and on macOS, shards balance on `tests/run-all.timings.macos` (macOS medians) instead of the Linux `tests/run-all.timings`.

```
  edit on a branch
       |
       v
  bin/test-affected ........... after each edit: the suites naming a changed file,
       |                        cached per suite
       v
  bash tests/run-all.sh ....... once, before PR open: diff-scoped suites + the
       |                        always-on lints (cache hits from the step above)
       v
  commit --> push --> PR ...... repokit.yml (pr-shape, owners, secret-scan)
       |                        test.yml lint (ubuntu-latest, ~30s)
       |                        test.yml fast lane (<=600s weight: 1-3 ubuntu / 1-2 macOS;
       |                        label/path-gated macOS) or full sharded fallback
       v
  merge to master ............. test.yml full sharded matrix (5 ubuntu + 2 macOS)
       |
  nightly (04:00 ICT) ......... test.yml full sharded matrix (5 ubuntu + 2 macOS)
       |
       v
  cutting a release
       |
       +--> gh workflow run test ........ full sharded matrix, on demand
       +--> git push origin v<x.y.z> .... the same full matrix, on the tag
       |
       v
  KIT_RUN_ALL=1 bash tests/run-all.sh --all ... the full glob (13-15 min);
                                  before the tag, never on a commit; without
                                  CI or KIT_RUN_ALL=1 it refuses (exit 64)
```

## Weekly scheduler

The kit ships ONE weekly LaunchAgent: a dispatcher over a declarative jobs list (session-intel digest, `reflect propose`, print-only unless `BACKLOG_STAGE_AUTO=1` is set in `~/.config/kit-weekly/env`; adding a job = one line, never a new plist). Consumer instantiates it: `bash deploy/macos/install`; runbook at [`deploy/macos/README.md`](../../deploy/macos/README.md).

## External dependencies

Install these alongside; the kit does not bundle them.

- [Context Hub](https://github.com/andrewyng/context-hub) - `npm install -g @aisuite/chub`
- [Context7](https://github.com/upstash/context7) - MCP server for library docs
- [codebase-memory-mcp](https://github.com/DeusData/codebase-memory-mcp) - AST-level codebase indexing

The required and recommended tools, and the formatters the auto-format hook detects, are listed in [`architecture.md`](architecture.md) "Dependencies".

## Codebase index (opt-in)

If `codebase-memory-mcp` is installed, the
`codebase-index.sh` SessionStart hook keeps the current repo's structural index fresh
in the background (built on the first session in a repo, incremental refresh after),
so `/kit:spec` and `/kit:execute` query the index (`search_code`, `search_graph`,
`get_architecture`, `trace_path`) instead of grepping, cutting orientation cost. With
the tool absent the hook no-ops and the kit greps exactly as before, nothing to
configure and nothing breaks. Enable: put the binary on `PATH`, run
`claude mcp add --scope user codebase-memory -- codebase-memory-mcp`, then re-run
`install.sh`.

## Archive tags

The public release tree carries the kit, its design record, and its living docs. Dated working history is pruned at minor release cuts into an archive tag so the working tree stays small without losing provenance.

**What a release prune removes** (dated working records nothing reads at runtime):

- `docs/verification/`: one-off proof-of-done records and run logs (except the runtime files and `gauntlet/` listed below)
- `docs/implementation-notes/`, `docs/retro/`, and `lib/*/docs/implementation-notes/`: per-spec delta logs and cycle retros
- `docs/research/`: dated scans (`research/foundations/` stays)
- `docs/briefs/`: shipped working briefs (`README.md` and `TEMPLATE.md` stay)
- `docs/absorption/`: dated reports (`README.md` and `TEMPLATE.md` stay)

**What always stays in the public tree:**

- `docs/specs/`, `docs/decisions/`, and `CHANGELOG.md`: the design record and release history
- `docs/verification/gauntlet/`: the corpus the `gauntlet-proof-audit` skill checks
- Files code, tests, or commands read at runtime: `docs/verification/README.md`, `task-types.md`, `test-design-standard.md`, `rejected-findings.md`, `COUNTS.md`, `done-modes.md`, the lanes-as-data baseline, and the ceremony-lens baseline
- Every `README.md` and `TEMPLATE.md` in the pruned folders

**Read or restore an archived file:** a prune removes files in a single commit without rewriting git history. Maintainers keep the pre-release history at `history/master-pre-squash` and release archive tags (starting with `history/2026-10-27`) in a private archive repo:

```bash
git -C <private-archive-repo> show history/2026-10-27:docs/verification/advisor.md
```

Specs, decisions, and `CHANGELOG.md` keep their historical paths as written; living docs and code comments cite archived files as `history/<date>:<path>`. Nothing changes for new work: proof of done still goes in `docs/verification/`, implementation notes in `docs/implementation-notes/`, retros in `docs/retro/`, research in `docs/research/`, and working briefs in `docs/briefs/`.
