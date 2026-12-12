# codex

Keeps the Codex hooks trustworthy, in the repo and on a machine. Each command in `hooks/codex-hooks.json` pins the sha256 of the hook file it runs: editing a hook makes its pin stale, and `repin.sh` rewrites the pins. Codex itself approves the hooks by a hash of the installed plugin folder: `approve.sh` gives that approval, only to files that match devkit master.

**Entry points**
- `lib/codex/repin.sh [kit-root]`: recompute every pin and rewrite `hooks/codex-hooks.json` in place. It writes nothing when all pins are fresh.
- `lib/codex/repin.sh check [kit-root]`: verify only. Exit 0 when fresh, exit 1 naming each stale file.
- `lib/codex/approve.sh update [tag|commit]`: pin Codex to that commit (default: newest `v*` tag), reinstall the plugin, verify it, approve its hooks.
- `lib/codex/approve.sh`: verify and approve what is installed.
- `lib/codex/approve.sh check`: verify only. Exit 0 when every file matches git and every hook is approved.

`approve.sh` refuses (exit 1) and approves nothing when the commit is not on `consolelabs/devkit` master, when a file is changed, missing, extra or a symlink, when the `.git` folder Codex keeps holds anything but git data and a plain config, when Codex does not list exactly the 12 `kit@devkit` hooks, or when the folder changes during the check. `bundle.py` reads each file once, compares it with git, and computes from those same bytes the folder hash Codex approves, so the approval covers exactly what was checked. It clones from GitHub on each run, so a local checkout cannot vouch for itself. Adding a hook to the manifest means raising `HOOK_COUNT` in the script.

The pinned file list is read from the manifest, so a new hook needs no change in `repin.sh`. `kit-root` defaults to the repo that holds the script.

**Tests**: `bash tests/test-codex-hooks.sh` (its "Codex trust repin" block drives `repin.sh`). It turns red when a pin is stale. `bash tests/test-codex-approve.sh` drives `approve.sh` against a fake Codex and a local fixture repo.

**Spec and docs**: `docs/specs/SPEC-288-codex-hook-parity.md`.
