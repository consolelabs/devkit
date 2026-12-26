# Consumer contract

What a project or machine needs so a repo works with the devkit. This is a reference page, not a tutorial: read `AGENTS.md` (the operate-contract itself) and `WORKFLOW.md` (the lane x phase gate matrix) for how to work in such a repo.

## What a repo on the kit carries

| Target | What it is |
|---|---|
| `AGENTS.md` | A small pointer (the `kit:agents-pointer` marker) to the installed kit's operate-contract |
| `WORKFLOW.md` | Pointer to the installed kit's lane x phase gate matrix |
| `CLAUDE.md` (managed block) | `@AGENTS.md` import + the classify/gate one-liners, inside `<!-- kit:adopt --> ... <!-- /kit:adopt -->` markers. A repo with no `CLAUDE.md` keeps the block in `AGENTS.md` |
| `docs/verification/README.md` | The proof-of-done marker; its presence opts the repo into the ship-gate |
| `kit.toml` `[dev.*]` or `.kit.toml` | Project gate and module settings |

The kit ships no command that writes these files; `examples/hello-spec/` shows them.

## The `KIT_LEDGER_DIR` knob

One root, shared by the write-side ledger and the read-side `stats` projection. Precedence
(`lib/telemetry/kit-log-dir.sh`):

1. `$KIT_LEDGER_DIR` env var, explicit (empty is a fatal error, never silent fall-through).
2. `$DWARVES_KIT_LOG_DIR` env var, back-compat alias.
3. `[ledger].location` in `.kit.toml` (project) / `kit.toml` (kit-root): `"isolated"` ->
   `$PWD/.kit/logs`, `"shared"`/unset -> the XDG default, anything else -> that literal path.
4. `${XDG_STATE_HOME:-$HOME/.local/state}/devkit/logs` (with `dwarves-kit/logs` fallback) -- the hardcoded default, outside
   `~/.claude` so a plugin reinstall can never wipe the corpus.

Pick **shared** (default) when several adopted projects should feed one run corpus for
`/kit:retro` and the effectiveness eval. Pick **isolated** (or an explicit path) when a
project's ledger must not mix with anything else on the machine.

## The unified `<project>/kit.toml` override (and legacy `.kit.toml`)

A project keeps its keys under `[dev.*]` in `kit.toml`, or in `.kit.toml`. `[dev.gate] lane_gates = true` and `proof_of_done = true` turn both gates on; the `kit.toml` defaults are both off. Only the keys you set win; everything you omit inherits legacy `.kit.toml` (`[*]`), then the operator `kit.toml`, then the kit-root `kit.toml` default (`lib/config/kit-config.sh` resolves project `kit.toml [dev.*]` > project `.kit.toml [*]` > operator > kit-root > default; a missing file at any layer is skipped). `[repo].protected_paths` (and legacy `[repo].door_paths`) in `kit.toml` (or `protected_paths` / `door_paths` in `repokit.toml`) is automatically inherited into devkit's hard-path lane floor alongside `[dev.lanes] extra_hard_paths`.

The operator file lives at `${XDG_CONFIG_HOME:-$HOME/.config}/devkit/kit.toml`
(falling back to `${XDG_CONFIG_HOME:-$HOME/.config}/dwarves-kit/kit.toml`; `KIT_CONFIG_OPERATOR` overrides the directory). It holds the keys that name per-operator
paths, such as `wrap.activity_log` and `precedent.registry`, so they survive a kit upgrade
instead of living in the kit checkout. It carries the same trust as the kit root: it sits on
the operator's machine and never rides inside a pull request, so `kit_config_get_root` reads
it and still skips the project `.kit.toml`.

`install.sh` (or the plugin) wires module hooks; no hook reads `[modules]` at hook-fire time. Which modules carry hooks, and which only expose commands or skills, is the `hooks` column of `lib/config/modules.tsv`, the one module table.

## The stable entrypoint

Reference `$DWARVES_KIT/bin/<name>`, never a deep `lib/<subsystem>/<file>.sh` path.
The managed `CLAUDE.md` block already does this for you:

| Stable entrypoint | Forwards to |
|---|---|
| `bin/board` | `lib/board/board.sh` (incl. `board promote`, the staged-candidate human gate, ex `add-backlog`) |
| `bin/classify` | `lib/classify/classify.sh` |
| `bin/gate` | `lib/gate/gate.sh` |
| `bin/goal` | `lib/goal/goal.sh` |
| `bin/mega` | `lib/mega/mega.sh` |
| `bin/precedent` | `lib/precedent/precedent.sh` (`find "<words>" --surface records\|inventory\|all`, `--quiet` the close-out form, `--explain <label>`; registry rows are `<kind> <path> [label=NAME] [depth=N]` for `repo\|scripts\|skills\|crons\|memory\|learnings\|exec\|commands\|agents` (`learnings` = a browser-harness per-site recipe dir, one `manifest.json` per site; `exec` = executables under a dir to `depth` levels; `skills` walks category dirs; `commands` and `agents` read `<dir>/*.md`; the last four take a glob and `label` names the source harness or tenant), `find` takes `--layer\|--cluster\|--kind` filters and prints a query equal to an item name (or `kit:<name>`) first in an `exact` section, `index [--layer\|--cluster\|--kind] [--out <file>]` prints a markdown page of every item grouped by cluster, layer and kind with the declared `estate` fields (SKILL.md/agent/command `metadata.estate`, tool.toml `[estate]`, script header `# estate: k=v`), resolved `--registry` > `PRECEDENT_REGISTRY` > `kit.toml [precedent] registry` (operator or kit-root only, never a project `.kit.toml`) > `${XDG_CONFIG_HOME:-$HOME/.config}/devkit/inventory.txt`) |
| `bin/preview` | `lib/preview/preview.sh` (`<branch> [--app <name>] [--to /page] [--install]`, `--list`, `--stop`, `--clean`; page: [`preview.md`](preview.md)) |
| `bin/queue` | `lib/queue/queue.sh` |
| `bin/reflect` | `lib/reflect/reflect.sh` (`reflect debt <list\|collect\|mark-paid>`, `reflect propose`, `reflect drain`; renamed from `learn` by ADR-0036) |
| `bin/session` | `lib/session/session.sh` (`session <intel\|observe\|recall\|report\|semantic>`, ex the five `bin/session-*`) |
| `bin/spec` | `lib/spec/spec.sh` |
| `bin/stats` | `lib/stats/` (via `uv run --project`) |
| `bin/wrap` | `lib/wrap/wrap.sh` (`scan` report-only; `apply [--apply] [--worktrees]` branch delete + worktree remove + `--ff-only` pull, plus the origin delete of branches whose same-repo PR merged at their exact tip (`[wrap] delete_merged_remote_branches`, root-only, default `true`), plus opt-in `--archive-unmerged` (never under `--own`): pushes every local branch not current/default/worktree-held with a commit `git cherry origin/<default>` marks unique to `origin refs/archive/<slug>-<date>` (no force), deletes the local branch only once that push lands, dry-run by default; plus opt-in `--archive-worktrees` (never under `--own` or `--no-pull`, needs `lsof`): a stale (`[wrap] archive_worktree_min_age_hours`, root-only, default `72`) worktree whose branch is unmerged, whose detached HEAD carries a commit origin lacks, or that is dirty goes to `origin refs/archive/<slug>-<date>` through a create-only lease, uncommitted files as a temp-index snapshot commit, then the worktree is removed and its branch deleted, leased to the HEAD it read; `--no-pull` (a step 0 stop) skips the pull and the stray-commits move (`SKIP pull: --no-pull`, `SKIP stray commits: --no-pull`), pushes nothing for stray lines (`SKIP stray lines: --no-pull (N lines in <file> stay local)`), skips the worktree and all-branches sweeps unless `--own` names the session's worktrees, still runs the `--own` tidy and the origin sweep, and refuses `--pull-only` (exit 64); `--pull-only` runs exactly `fetch --prune` + default-branch resolution + the pull section (union carry, `wrap.pull_past_dirty`) alone, no worktree/branch/archive/origin-branch/stray-line/stray-commit write; refuses to combine with `--worktrees`, `--archive-unmerged`, `--own`, or `--tips-file` (exit 64); a default branch ahead of origin prints `NOTE: <default> is N commits ahead of origin/<default>` and is never carried: merely ahead of un-moved origin the pull is a no-op (exit 0), diverged it still fails (`FAILED pull --ff-only`, exit 2); an unresolved default branch exits 2, and under `--apply` so does a pull skipped by a held `index.lock` (plain `apply` exits 0 on both); the tip snapshot and `gh auth status` probe do not run; `land <worktree> [--no-pull]` (`--no-pull` skips the closing fast-forward, `SKIP pull: --no-pull`, and writes nothing in the main checkout); `merge [--apply] [--no-pull] [--pr N] [--verify C]` one own green PR per call (`--no-pull`, a step 0 stop, skips any PR whose head branch the main checkout holds, whatever its state: `SKIP #<n>: head <branch> is checked out in the main checkout (--no-pull)`) (`--pr` names exactly one own open PR, marking a draft ready first), base = default branch, mergeable, checks green, no unresolved threads, no open dependents, a draft is a SKIP line; a CONFLICTING own PR runs the shared merge cycle first (`origin/<default>` merged into the branch, a generated file resolved through its generator, a pure-addition CHANGELOG union kept, anything else refused and left for the squash-equivalent fallback; `--verify C` runs once between the merge commit and the fast-forward push, and a re-merge that cannot restore cleanly keeps its checkout for a human); `log` prepends a dated line to `[wrap] activity_log (from a worktree of the log's repo, the worktree's copy is written)`, operator or kit-root `kit.toml` only, path must resolve under `$HOME`; `default-branch` prints the detected name; `deploy-wait <owner>/<name> <sha> [--check <substr>]... [--timeout <secs>]` reads a SHA's check runs until every match is completed, highest id per name, exit 0 only when all concluded `success`, 1 a failure (names printed), 2 a gh or read error, 124 timeout, writes nothing; `rebase <worktree>` rebases a worktree's branch onto `origin/<default>` (never the main checkout), regenerating `docs/reference/FEATURES.md` when the worktree carries `lib/registry/feature-registry.sh` and keeping both sides of a `CHANGELOG.md` conflict only when both sides purely added lines, else `git rebase --abort` and exit 1 naming the paths; the stage set is marker-scanned before `git add`, the only commit is one regeneration after the rebase, never pushes, exit 64 usage or a non-worktree path; `follow-mode [lanes\|all]` prints step 10's mode and lanes from `[wrap] follow_through` (`off`, `lanes`, `all`; root-only, default `off`; any other value prints one line and runs as `off`)) |

The one-release `learn` deprecation forwarder to `bin/reflect` was removed at 2.4.0;
callers still on it must repoint to `bin/reflect` (same verbs, same arguments, same exit codes).
The table above lists the main entrypoints, not every file in `bin/`;
`ls bin` is the full set.

Module CLIs keep their module names (ADR-0034 two-class rule): `bin/prose-rag`,
`bin/worktree-provision`, `bin/proof-capture`.

A consumer that points at `bin/<name>` survives an internal `lib/` reorg unchanged; a consumer
that reaches a deep lib path does not.
