# Root cause: Codex hook approvals drift after a git refresh

Branch `fix/codex-hook-stability`, cut from `origin/master` at `94d007d0` (PR #1304 merged). Stopped at a safe point: proof done, no code fix yet, no host changes.

## Cause (proven in isolation)

Codex approves plugin hooks by a SHA-256 over the whole plugin folder, `.git` included (codex-rs `hooks/src/engine/plugin_fingerprint.rs`; only `__pycache__`, `.venv`, `*.pyc`, `*.egg-info` are skipped). Any `git status` (or other index-refreshing git command) run inside `~/.codex/plugins/cache/devkit/kit/<version>/` rewrites `.git/index` (the stat cache), which changes the folder hash, so all 12 approvals turn `modified`.

Live evidence on the Mini: `config.toml` written 22:10:47 by `approve.sh update master`; `.git/index` and the `.git` dir mtime 22:15:07; nothing else under the plugin root is newer. Now `approve.sh check` prints `2470 files match ... at 94d007d0; hooks: 12 modified`.

Isolated proof, `bash docs/implementation-notes/codex-hook-stability-iso-proof.sh` (pass a pre-fix plugin backup as the first argument to copy it twice into a temp dir; never writes the live install):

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

The tool log shows a diagnostic shell running `git status --porcelain` in the plugin folder at 22:15:07, the same second as the index write. The Codex test turn had already finished. Any client that refreshes the index can cause this, so setting optional locks only in kit commands would leave the bug open.
