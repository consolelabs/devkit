# Implementation notes: agent-skill-adapters

Deltas from the approved design:

- **Aliased skills root.** `install.sh` links no adapter when `~/.agents/skills` is the same folder as `~/.claude/skills` or the repo's `.agents/skills`. The design did not name this case; linking there would break the "never in Claude's folder" rule.
- **Ownership by target or by resolution.** A kit reached through a symlinked path still recognises its own links. A checkout with no adapters folder owns nothing by resolution.
- **Size check counts the whole file**, not only the body.
- **`bin/test-affected` gained one row.** A hand edit of a committed adapter picked only the plugin-hooks area, so the PR lane would have skipped the drift check.
- **Old ShellCheck warnings fixed** in three files this change touches, because the PR shape check lints whole changed files. No behavior change.
