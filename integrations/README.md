# Integrations

Integrations that connect the kit to other tools. Nothing here installs itself; `install.sh` or `board hermes link` does it.

- `hermes/skills/` , Hermes agent skills (`kit-board`, `kit-precedent`) that `board hermes link` installs into a Hermes profile.
- `agent-skills/` , generated `kit-<name>` skill adapters that let Antigravity, Codex and Devin run 10 lifecycle commands. `install.sh` links them into `~/.agents/skills/`. Do not edit a `SKILL.md` by hand: change `manifest.tsv` or the command, then run `bash lib/registry/agent-skills.sh generate`.
- `claude-code/` , Claude Code mods that `install.sh` loads: `/board` (draws `bin/board` output in a side pane) plus four vendored mods (secrets-veil, memory-lens, loop-detective, context-inspector). Details in `claude-code/README.md`.
