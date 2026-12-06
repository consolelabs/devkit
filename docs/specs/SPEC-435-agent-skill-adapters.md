# Spec: thin generated skill adapters let agy, Codex and Devin run ten lifecycle commands

Generated: 2026-12-07
Status: SHIPPED on merge (branch `feat/agent-skill-adapters`)
Lane: normal (the classifier suggested full on kit-machinery, and the diff floor reads full because `install.sh` is a door path; the operator did not assign full, so the independent second review covers that path)
Depth: standard (how each runtime finds and truncates skills was measured before this spec; the results are below)
Type: spec-feature
File: `docs/specs/SPEC-435-agent-skill-adapters.md`
References: `install.sh` (the two skill-link loops and the uninstall block); `lib/codex/repin.sh` (the generate and check pattern); `docs/reference/PHILOSOPHY.md` N4 (one generated per-host adapter, no hand-kept copies); `tests/test-skills-root.sh`

## Problem

`AGENTS.md` tells every runtime to use `/kit:think`, `/kit:design`, `/kit:debug` and `/kit:grill`. Only Claude Code can: the commands live in `commands/*.md`, which Antigravity (`agy`) and Codex never read. The same holds for `wrap`, `ship`, `verify`, `docs`, `review` and `retro`.

Sharing the command files directly fails for measured reasons:

| Runtime | Limit |
|---|---|
| `agy` | loads the first 24,000 bytes of a skill body; `commands/wrap.md` is about 28,000, and the lost part holds its "does NOT do" list |
| Codex | ignores a symlinked `SKILL.md`; a symlinked folder works |
| Claude Code | lists everything under `.agents/skills/`, so an adapter there would show `kit:kit-wrap` beside `kit:wrap` |

## Solution

### Approaches considered

Shape: one written procedure must be runnable by readers with different size and format limits -> software distribution -> a generated thin adapter over one source.

| approach | why not |
|---|---|
| move each command body into `.agents/skills/` | `wrap` is cut by `agy`; bare `review` and `verify` would land in `~/.claude/skills` |
| symlink `SKILL.md` to `commands/<name>.md` | Codex ignores it; `wrap` is cut by `agy` |
| generate at install time into `~/.agents/skills` | real files there make ownership and upgrades harder |
| **chosen**: committed generated adapters, linked by folder | |

### Chosen approach + why

`integrations/agent-skills/manifest.tsv` lists ten commands and a runtime note for each. `lib/registry/agent-skills.sh generate` writes one `kit-<name>/SKILL.md` per row: the command's own description, how to find the kit root, an order to read the whole command file, a short map of Claude-only terms, and the note. `check` regenerates and compares, so a changed description cannot drift. `install.sh` links the folders.

### Design record

- **Outside `.agents/skills/`.** Claude Code's list stays as it is.
- **One ownership test.** A link is the kit's when it points, or resolves, into `integrations/agent-skills/` of this checkout. Link, prune and uninstall all use it. Anything else is left alone.
- **Aliased skills root.** When `~/.agents/skills` is the same folder as `~/.claude/skills` (or the repo's `.agents/skills`), no adapter is linked and one `[warn]` line says why. Linking would put `kit-*` into Claude's folder.
- **Size on the whole file.** The limit applies to the body; the check counts the whole file, which is stricter and simpler.
- **`kit-wrap` is narrow.** Landing half only, merging only PRs named with `--pr`. The owner approved this scope.

### Extensibility & boundaries

- A new command is one manifest row plus `generate`.
- No change to `commands/`, `.claude-plugin/` or `.agents/skills/`.
- An adapter is instructions. It enforces nothing; the hook manifests do.

## Picture

```
commands/wrap.md  (the one source)
  |                                 ^
  | Claude Code plugin              | read in full at run time
  v                                 |
/kit:wrap          integrations/agent-skills/kit-wrap/SKILL.md  (generated)
                                    ^
                                    | folder symlink from install.sh
                   ~/.agents/skills/kit-wrap   <- agy, Codex, Devin
```

## After state

- After `bash install.sh`, `~/.agents/skills/` holds ten `kit-<name>` folder links, in plugin and bash installs alike.
- `~/.claude/skills/` holds none.
- A changed command description without a regenerate turns `tests/test-meta.sh` red.

## Acceptance Criteria (global)

- AC1: `agent-skills.sh check` exits 0 on the committed tree and 1 on a changed description, a row with no command, a file over 24,000 bytes, a `name` that differs from its folder, an orphan folder, or a symlinked `SKILL.md`.
- AC2: both install modes create exactly the ten folder links in `~/.agents/skills` and none in `~/.claude/skills`; each `SKILL.md` behind a link is a real file.
- AC3: step 1 of every adapter, run as printed, finds a kit root that holds `commands/<name>.md`.
- AC4: a second install changes nothing.
- AC5: uninstall removes the kit's links; a foreign `kit-wrap` folder and a link to `/tmp` survive install and uninstall.
- AC6: a dangling link into the kit's adapters is pruned; a dangling link elsewhere survives.
- AC7: `tests/test-meta.sh` runs `check`.

## Tasks

- [x] TASK-001: manifest, generator, ten adapters. Acceptance: AC1, AC3.
- [x] TASK-002: `install.sh` link, prune and uninstall. Acceptance: AC2, AC4, AC5, AC6.
- [x] TASK-003: drift check in the meta suite, docs, changelog. Acceptance: AC7.

## Test plan

| row | AC | case (`tests/test-agent-skills.sh` unless named) | category |
|---|---|---|---|
| A1 | AC1 | clean tree passes; each defect fails with its own reason line | negative |
| A2 | AC2 | links, real files and an empty `~/.claude/skills`, per mode | wiring |
| A3 | AC3 | step 1 run under `sh` from `/` | end to end |
| A4 | AC4 | link snapshot unchanged after a second install | regression |
| A5 | AC5, AC6 | foreign folder, foreign link, two dangling links | negative |
| A6 | AC7 | `tests/test-meta-docs-registry.sh` | wiring |

## Verification

```
bash tests/test-agent-skills.sh
bash tests/test-skills-root.sh
bash tests/test-bash32-parse.sh
bash scripts/check.sh
```

Proof of done: `docs/verification/agent-skill-adapters.md`.

## Edge Cases

1. The kit checkout moved: old links point at the old path, so install warns and leaves them. Remove them by hand, then run install again.
2. A checkout with no `integrations/agent-skills/` owns no link by resolution, so its uninstall removes no foreign link.
3. Reverting this change before uninstalling leaves dangling links. Run `bash install.sh --uninstall` first, or remove the `kit-*` links by hand.

## Out of Scope

- The other 29 commands.
- Hook registration for `agy` and Devin.
- Operator-side setup that already links kit commands into Devin.

## Decision Log

- DEC-001: committed adapters with folder links, on the table above.
- DEC-002: an aliased skills root gets no adapters.
