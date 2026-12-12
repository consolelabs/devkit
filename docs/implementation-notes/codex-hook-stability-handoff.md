# Handoff: Codex hook approvals drift after a git refresh

Branch `fix/codex-hook-stability`, cut from `origin/master` at `94d007d0` (PR #1304 merged). Stopped at a safe point: proof done, no code fix yet, no host changes.

## Cause (proven in isolation)

Codex approves plugin hooks by a SHA-256 over the whole plugin folder, `.git` included (codex-rs `hooks/src/engine/plugin_fingerprint.rs`; only `__pycache__`, `.venv`, `*.pyc`, `*.egg-info` are skipped). Any `git status` (or other index-refreshing git command) run inside `~/.codex/plugins/cache/devkit/kit/<version>/` rewrites `.git/index` (the stat cache), which changes the folder hash, so all 12 approvals turn `modified`.

Live evidence on the Mini: `config.toml` written 22:10:47 by `approve.sh update master`; `.git/index` and the `.git` dir mtime 22:15:07; nothing else under the plugin root is newer. Now `approve.sh check` prints `2470 files match ... at 94d007d0; hooks: 12 modified`.

Isolated proof, `bash docs/implementation-notes/codex-hook-stability-iso-proof.sh` (copies the live install twice into a temp dir; never writes the live install):

```text
live install        sha256:4f894044...
copy A              sha256:4f894044...
copy B              sha256:4f894044...
-- negative control: copy B, no git command, read twice
B again             sha256:4f894044...
-- copy A: git status (refreshes the stat cache in .git/index)
index bytes         10a08152dea0 -> 9db77bd2126f
A after git status  sha256:dc7d8796...      <- hash changed
-- copy B: git status with optional locks off
B after no-lock     sha256:4f894044...      <- unchanged
```

Not yet found: WHICH process ran git in the plugin folder at 22:15:07. That minute matches the real Codex turn I ran after approving (`turn.py`, cwd a temp dir). A grep of `hooks/` and `lib/config`, `lib/gate` for `git status|diff|describe` against the kit root found nothing in the 12 Codex hooks (only `hooks/context-readiness.sh` and `hooks/permission-auto-approve.sh` mention `git status`, and neither is a Codex hook). Candidates still to check: Codex itself, a hook's lib call that runs git with cwd = plugin root, Orca or an editor indexing `~/.codex`.

## Done

- Cause proven with a negative control (above).
- Nothing changed on either Mac in this task. The Mini's approvals are currently `modified` (broken by the refresh, not by me). The Air: not checked in this task; same risk.

## Applied on each Mac (from the earlier PR #1304 task, still in place)

| | Mini | Air |
|---|---|---|
| Backup | `~/.codex/config.toml.bak-20261212-221029-approve` | `~/.codex/config.toml.bak-20261212-221201-approve` |
| Change | 12 stale `kit@dwarves-marketplace` hook-state tables removed; `[marketplaces.devkit] ref = "94d007d0..."`; 12 `kit@devkit` approvals | 5 stale tables removed; same pin and approvals |
| Undo | `cp` the backup back over `~/.codex/config.toml` | same |

## Recommended fix (not built yet)

Keep `.git` out of the approved bundle: Codex never needs the copied `.git` in its plugin cache (upgrades clone into `~/.codex/.tmp/marketplaces/devkit` and copy from there). Option A, preferred: in `lib/codex/approve.sh`, after verify and before approve, move `<root>/.git` aside to `~/.codex/.devkit-git-aside/<revision>/` (reversible, not a delete), then hash and approve a folder with no `.git`. A git command run there then finds no repo in the plugin folder and cannot touch the bundle. `bundle.py` would refuse a `.git` that reappears (it has no git counterpart), and `check` would say so.

Must verify before relying on A:
1. Codex does not reinstall or repair the plugin because `.git` is missing (restart Codex twice; install record and revision unchanged).
2. No kit code needs `git` inside the kit root under Codex (with `.git` gone, git walks up to parent dirs: make sure `~/.codex` and `$HOME` are not repos).
3. `approve.sh update` still works: Codex's ForceReinstall recreates `.git`, then approve.sh moves it aside again.

Option B, fallback: leave `.git`, and find and fix the refresher (`GIT_OPTIONAL_LOCKS=0` / `--no-optional-locks`). Weaker: any other tool running `git status` there breaks it again.

## Next steps

1. Find the refresher: on the Mini, re-approve, then `fs_usage -w -f filesys | grep 'kit/2.4.0/.git/index'` (needs sudo; or poll the mtime) while running one real Codex turn (`turn.py` pattern from `docs/verification/codex-hook-approval.md`).
2. Build option A in `lib/codex/approve.sh` + `lib/codex/bundle.py`, tests in `tests/test-codex-approve.sh`: (a) after approve, `git status` in the plugin folder leaves the hooks trusted; (b) negative control: with `.git` left in place, the same `git status` flips them to `modified`; (c) a `.git` that reappears is refused.
3. Update `docs/reference/install.md`, `docs/verification/codex-hook-approval.md` (or a new proof file), CHANGELOG.
4. Apply on both Macs (backup `config.toml` first; Air via `mini-run --host air`, use `--timeout 300`): run the PR head's `lib/codex/approve.sh update master` from a clone of the PR branch (the script itself still verifies the plugin against the `master` commit it pins).
5. Verify per host: 12 trusted; `git -C <plugin root> status` (forced refresh); still 12 trusted; a real fresh Codex shell turn with 0 devkit hook failures; an isolated tamper refusal on a scratch `CODEX_HOME`.
6. One PR with a Result card, cross-family review, CI green; do not merge, report the head.

Stale process caveat: an open Codex session keeps the approval state it started with; restart open sessions after re-approving.
