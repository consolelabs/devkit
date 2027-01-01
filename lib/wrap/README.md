# wrap

The landing step after ship. One pass over every repo a session touched: report state, merge green PRs, tidy worktrees and branches, and write the activity log. It removes the hand-rolled git cleanup at session close.

**Entry points**
- `lib/wrap/wrap.sh <verb>`: the dispatcher. `bin/wrap` forwards to it, and consumers call `bin/wrap`.
- `scan`: report only, never writes. Per repo it runs `git fetch` and one batched GraphQL read of the merged and open PRs at the same time; `--under` scans up to `WRAP_SCAN_JOBS` repos at once (default 8) and prints them in sorted order. Every network call is capped: `WRAP_GH_TIMEOUT` (30 s per gh call) and `WRAP_FETCH_TIMEOUT` (120 s per fetch); a stalled repo reports the timeout, leaves its squash-proof branches as LEAVE, and the rest of the scan goes on.
- `apply`: gated writes, dry run unless `--apply`. Covers the pull, merged-branch sweep, `--worktrees`, `--own`, `--archive-unmerged`, and `--archive-worktrees`.
- `sweep`: find repos under given roots (or `wrap.sweep_roots`), run the apply cleanup logic in parallel with per-repo locks and optional `--json` (`wrap-sweep/1`) output. Dry run by default.
- `merge`: merge one own green PR, then fast-forward the checkout it was handed (`land`'s pull; `--no-pull` skips it).
- `land`: land one hand-made worktree, or several in argument order, one at a time.
- `start`: open a worktree on a fresh branch, with `--pick` and `--carry`.
- `ship` (`wrap ship`): `start --carry`, commit the named paths, an explicit-only proof override, then `land`, as one call.
- `rebase`: a worktree branch onto `origin/<default>`, safe conflicts only.
- `log`, `stage`, `knowledge-root`: the activity line, a staged candidate, and the fenced knowledge dir.
- `check-title`: the merge title rule on its own, so a job can test a title before it opens a PR.
- `default-branch`, `follow-mode`, `deploy-wait`, `flick-7b`: small report verbs.
- `lib/wrap/report-lint.sh`: lints the `Needs you` section of a wrap report.

**Layout**
- `wrap-<verb>.sh`: one file per verb (`wrap-scan.sh`, `wrap-apply.sh`, `wrap-merge.sh`, and so on).
- `wrap-common.sh`, `wrap-carry.sh`, `wrap-pull.sh`, `wrap-ci.sh`: shared helpers that own no verb.

**Tests**: one suite per module in `tests/test-wrap*.sh`. Run `bash tests/run-all.sh --only test-wrap`.

**Spec and docs**: `docs/reference/wrap.md` holds the verb-by-situation table. The playbook that calls the verbs is `commands/wrap.md`.
