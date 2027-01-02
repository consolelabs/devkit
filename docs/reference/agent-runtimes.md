# Agent runtimes: one contract for four runtimes

Canonical integration specification for running devkit across **Claude Code**, **Antigravity (`agy`)**, **Codex**, and **Devin**. For the step-by-step setup guide, see [`../guides/runtimes.md`](../guides/runtimes.md). For per-hook messages and knobs, see [`hooks.md`](hooks.md).

## Runtime matrix

| Runtime | Operating contract | Portable skills | Hook manifest | How hooks run | What the owner must register |
|---|---|---|---|---|---|
| **Claude Code** | `AGENTS.md` + `CLAUDE.md` | `.agents/skills/` (symlinked as `skills/` and `~/.claude/skills/`) | `hooks/hooks.json` (plugin) or root `settings.json` (bash install) | Full hook set across SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, PreCompact, Stop, SessionEnd, Notification, PermissionRequest, StatusLine; every hook except `secrets-guard.sh` runs via `hooks/anchor-root.sh <hook>` | Install plugin (`/plugin marketplace add consolelabs/devkit`, `/plugin install kit@devkit`) or run `bash install.sh`, then start a new session |
| **Codex** | `AGENTS.md` | `.agents/skills/` plus 10 `kit-<name>` command adapters | `hooks/codex-hooks.json` (via `.codex-plugin/plugin.json`) | 8 shared PreToolUse and Stop guards via `hooks/anchor-root.sh --runtime codex --event <PreToolUse\|Stop> <guard>` with inline SHA-256 verification | Add plugin (`codex plugin marketplace add consolelabs/devkit`, `codex plugin add kit@devkit`), then `bash lib/codex/approve.sh update` to pin a release and approve the hooks; again after each release |
| **Antigravity (`agy`)** | `AGENTS.md` | `.agents/skills/` plus 10 `kit-<name>` command adapters | `hooks/agy-hooks.json` | 8 shared PreToolUse and Stop guards: PreToolUse via `hooks/agy-gate/run.sh`, Stop via `hooks/anchor-root.sh --runtime agy` | Set `DEVKIT_ROOT` to the kit checkout path and register `hooks/agy-hooks.json` in your `agy` hook configuration (inert until registered) |
| **Devin** | `AGENTS.md` | `.agents/skills/` plus 10 `kit-<name>` command adapters | `hooks/devin-hooks.json` | 8 shared PreToolUse and Stop guards via `hooks/anchor-root.sh --runtime devin --event <PreToolUse\|Stop> <guard>` | Set `DEVKIT_ROOT` to the kit checkout path and register `hooks/devin-hooks.json` in your Devin hook configuration (inert until registered) |
| **Other runtimes** | `AGENTS.md` | `.agents/skills/` (if supported) | None | Standalone `bin/<subsystem>` CLI works from any shell; hooks are advisory only | None |

## Shared hook entry (`hooks/anchor-root.sh --runtime`)

```text
  Claude Code ──────────────────────> anchor-root.sh <guard> ───────────────────> guard.sh
                                          (cd repo root, check [modules])

  Codex  (hooks/codex-hooks.json) ─┐
  agy    (hooks/agy-hooks.json)   ─┼─> anchor-root.sh --runtime <rt> --event <ev> <guard>
  Devin  (hooks/devin-hooks.json) ─┘        |
                                            +-> jq -f hooks/entry-normalize.jq  (normal form)
                                            +-> check [modules] (spine always runs)
                                            +-> watchdog (DEVKIT_ENTRY_TIMEOUT, default 28s)
                                            +-> guard.sh (plus shell/patch path scan for secrets-guard)
                                            `-> runtime-specific deny / ask / continue output
```

For agy, one `hooks/agy-gate/run.sh` row per tool stands in front of this entry on PreToolUse. Its compiled gate answers a routine call alone and starts `anchor-root.sh` only for a guard that could stop the call. Without the binary it starts all of them.

### The 8 shared guards

`codex-hooks.json`, `agy-hooks.json`, and `devin-hooks.json` wire the same 8 guards across two events:

- **PreToolUse (7 guards):** `safety-gate.sh`, `ship-gate.sh`, `commit-format.sh`, `board-row-gate.sh`, `batch-debt-warn.sh`, `secrets-guard.sh`, `money-gate.sh`.
- **Stop (1 guard):** `anti-rationalization.sh`.

Spine guards (`safety-gate.sh`, `secrets-guard.sh`, `ship-gate.sh`, `commit-format.sh`, `anti-rationalization.sh`) run unconditionally. Module-gated guards check `lib/config/hook-module.sh` against `lib/config/modules.tsv` and exit 0 when their module is off.

### Tool-name and payload normalization (`hooks/entry-normalize.jq`)

`entry-normalize.jq` translates runtime stdin JSON into Claude Code normal form before invoking the guard:

| Normal tool | Codex | Antigravity (`agy`) | Devin |
|---|---|---|---|
| `Bash` | `Bash` | `run_command` | `exec` |
| `Read` | (via `Bash`) | `read_file`, `view_file` | `read` |
| `Write` | (via `apply_patch`) | `write_file` | `write` |
| `Edit` | `apply_patch` | `edit_file`, `replace_file_content`, `multi_replace_file_content` | `edit`, `apply_patch` |
| `Grep` | `Grep` | `grep_search` | `grep` |
| `Glob` | `Glob` | `find_by_name` | `glob` |

Working directory resolution:
- **Codex:** `.cwd`, else `$PWD`.
- **Antigravity (`agy`):** `.cwd`, else `.workspacePaths[0]`, else `$PWD`.
- **Devin:** `.tool_input.workdir`, else `$DEVIN_PROJECT_DIR`, else `.cwd`, else `$PWD`.

For `secrets-guard.sh` on `PreToolUse`, `anchor-root.sh` also extracts candidate file paths from `Bash` commands (resolving relative paths after `cd`) and `apply_patch` headers (`*** Add/Update/Delete File:` and `Move to/from:`) and runs `secrets-guard.sh` against each path.

### Decision mapping, redaction, and failure posture

`anchor-root.sh --runtime` redacts token-shaped strings (`ghp_*`, `sk-*`, `xox*-*`, `AKIA*`, 32+ hex strings) before emitting any reason text.

| Guard outcome | Codex | Antigravity (`agy`) | Devin |
|---|---|---|---|
| Block (`exit 2`) on PreToolUse | Reason on stderr, `exit 2` | `{"decision":"deny","reason":...}`, `exit 0` | Reason on stderr, `exit 2` |
| Block (`exit 2`) on Stop | Reason on stderr, `exit 2` | `{"decision":"continue","reason":...}`, `exit 0` | `{"decision":"block","reason":...}`, `exit 0` |
| Ask (`permissionDecision: "ask"`) | Treated as deny (`confirm by hand: ...`), `exit 2` | `{"decision":"ask","reason":...}`, `exit 0` | Treated as deny (`confirm by hand: ...`), `exit 2` |
| Advisory note (`additionalContext` / `systemMessage`) | Appended to `${TMPDIR:-/tmp}/devkit-entry.log`, `exit 0` | Appended to `${TMPDIR:-/tmp}/devkit-entry.log`, `exit 0` | Appended to `${TMPDIR:-/tmp}/devkit-entry.log`, `exit 0` |
| Internal error / timeout / missing `jq` | Blocking guards **fail closed**; note-only guards (`batch-debt-warn`) **fail open** and log to `${TMPDIR:-/tmp}/devkit-entry.log` | Same fail-closed / fail-open split | Same fail-closed / fail-open split |

### Codex SHA-256 trust pinning (`lib/codex/repin.sh`)

Every command in `hooks/codex-hooks.json` verifies the SHA-256 digests of `hooks/anchor-root.sh`, `hooks/entry-normalize.jq`, and its target guard script before calling `exec`. Modified hook code exits `2` (`dwarves-kit: trusted hook content changed`) until a maintainer runs `bash lib/codex/repin.sh` and the owner re-trusts the updated command strings in Codex `/hooks`. `bash lib/codex/repin.sh check` verifies pin freshness in tests.

### Codex hook approval (`lib/codex/approve.sh`)

Codex runs a plugin hook only while the whole plugin folder matches the hash it was approved with. `approve.sh update` sets the marketplace `ref` to one full commit, so Codex stops reinstalling at each start, then compares every installed file with git on `consolelabs/devkit` master and approves the 12 `kit@devkit` hooks. Any doubt is a refusal with nothing approved. Usage: [`install.md`](install.md#codex-plugin).

## Portable skills (`.agents/skills/`)

All portable `SKILL.md` playbooks live in `.agents/skills/<name>/SKILL.md` (with root `skills` symlinked to `.agents/skills` for Claude Code compatibility). `install.sh` symlinks every skill into both `~/.agents/skills/` and `~/.claude/skills/`, so Claude Code, Antigravity, Codex, and Devin discover the same skill set without duplicate copies. See [`skills.md`](skills.md) for the roster.

## Lifecycle command adapters (`integrations/agent-skills/`)

Fourteen lifecycle commands and one agent also run in Antigravity, Codex and Devin, as the skills `kit-wrap`, `kit-ship`, `kit-verify`, `kit-docs`, `kit-review`, `kit-retro`, `kit-grill`, `kit-think`, `kit-design`, `kit-debug`, `kit-execute`, `kit-spec`, `kit-spec-critique`, `kit-greenlight` and `kit-slop-stripper`. Codex may show the name as `kit:kit-wrap`. `kit-spec-validate` is not an adapter: `/kit:spec-validate` is an alias stub for `/kit:spec-critique`.

```text
  commands/wrap.md  (the one source)
    |                                  ^
    | Claude Code plugin               | read in full at run time
    v                                  |
  /kit:wrap            integrations/agent-skills/kit-wrap/SKILL.md  (generated, about 1.5 KB)
                                       ^
                                       | folder symlink from install.sh
                       ~/.agents/skills/kit-wrap   <- agy, Codex, Devin
```

- **Thin on purpose.** `agy` loads only the first 24,000 bytes of a skill body, and `commands/wrap.md` is longer. The adapter holds no command text. It finds the kit root, tells the agent to read the whole command file, and translates Claude-only terms.
- **Folder links, real files.** Codex ignores a symlinked `SKILL.md`, so `install.sh` links the folder.
- **Agent-file mode.** A manifest row with a third column `agent` makes the adapter read `agents/<name>.md` instead of `commands/<name>.md`. `kit-slop-stripper` is the one row today. The agent's `tools:` and `model:` frontmatter do not bind in these runtimes; the adapter says so and labels the result "self-checked, not independent".
- **Runtime notes.** `integrations/agent-skills/manifest.tsv` holds one row per adapter with its note. `kit-wrap` runs the landing half only and merges only PRs named with `--pr`.
- **Instructions, not enforcement.** An adapter tells the agent what to do. Only the registered hook manifest blocks anything.
- **Change one.** Edit the command or the manifest, then run `bash lib/registry/agent-skills.sh generate`. `agent-skills.sh check` fails on drift and runs inside `tests/test-meta.sh`.

## Authoring surfaces and CLI fallback

- **Slash commands (`commands/*.md`) and subagent prompts (`agents/*.md`)** are Claude Code authoring surfaces. The 14 commands above reach the other runtimes through their adapters; the rest are Claude Code only.
- **Standalone CLI (`bin/<subsystem>`)** works identically in every runtime and bare terminal without slash commands (for example `bin/board`, `bin/classify`, `bin/gate`, `bin/spec`, `bin/stats`, `bin/wrap`, `bin/precedent`).
- **Session lifecycle hooks** (`SessionStart`, `UserPromptSubmit`, `PostToolUse`, `PreCompact`, `SessionEnd`, `Notification`, `PermissionRequest`, `StatusLine`) run only in Claude Code today; `codex-hooks.json`, `agy-hooks.json`, and `devin-hooks.json` cover `PreToolUse` and `Stop`.
