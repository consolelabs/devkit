# Install options and modules

How the kit gets onto a machine and which parts it wires. The short path is [`../QUICKSTART.md`](../QUICKSTART.md): install the plugin. This page holds the layers, the module table, and the other install routes.

## Install layers and modules

Layered by design: the spine installs unconditionally. It is the hooks that guard push, merge, secrets and commit format, the irreversible boundary. A fresh install also turns on the `core` modules, today just `board`. Everything else is an opt-in module via `--with <a,b,c>`, recorded in your own project's `kit.toml [modules]` (a per-consumer install record, re-runnable; never a runtime registry a hook reads back). Run the installer with no `--with` at all to get the spine plus `board`.

**One table.** Every module's name, hooks (with their event), CLIs and default live in one file, [`lib/config/modules.tsv`](../../lib/config/modules.tsv). `install.sh` reads it; `tests/test-modules-table.sh` pins `settings.json`, `hooks/hooks.json`, `kit.toml` and the registry to it. **Behavior change for new installs only:** before, a default `adopt` seeded `session` and `advisor` on; now only `board` starts on, and session, advisor, cosmetic, money_gate and prose_rag are opt-in. An existing install keeps the modules it has, a re-run never adds the core set, and an existing `.kit.toml` is never rewritten.

| Module | What it wires | Kind |
|---|---|---|
| `board` | `backlog-stage` (SessionEnd: stage session work-items to a staging file, opt-in via `BACKLOG_STAGE_AUTO=1`, default off; also wired on SessionStart as `--surface`); that pass also runs `intake-sweep` (consumer-declared deferred-link sources, config-gated); `board-row-gate` (PreToolUse Bash: blocks a commit that adds a new board row without a `board-row-ok: <reason>` line) | hooks |
| `session` | `context-readiness`, `pre-compact-backup`, `post-compact-reinject`, `harvest`, `batch-debt-warn` (advisory PreToolUse: warns on a second PR merge with no lane start in the gate ledger), `context-budget` (warns once at 200k tokens of live context, again at 250k, `KIT_CTX_WARN_TOKENS`/`KIT_CTX_STRONG_TOKENS`; the legacy `KIT_CTX_WARN_PCT`/`KIT_CTX_STRONG_PCT`/`KIT_CTX_WINDOW` percent mode applies only when a `_PCT` variable is set); plus a PATH shim for the `session` CLI (`session <intel\|observe\|recall\|report\|semantic>`: the five prefixed CLIs collapsed into one entry) | hooks + CLI |
| `advisor` | `context-hints` (session-elapsed + keyword skill hints) | hooks |
| `cosmetic` | `notification`, `permission-auto-approve` | hooks |
| `queue` | `/kit:mega` + `/kit:dispatch` machinery (`lib/queue/orchestrate.sh`), the overnight queue launcher (`lib/queue/queue.sh`) | hookless (lib) |
| `stats` | the `stats` CLI, a read-only projection over the run/gate ledgers | hookless (uv CLI) |
| `weekend_batch` | the debt-paydown reader/closer (`bin/reflect debt`; engine `lib/reflect/weekend-batch.sh`, renamed from `learn`), invoked by a consumer's own skill or directly | hookless (lib) |
| `worktree` | `worktree-provision` on PATH (manual worktree env-symlink + install provisioner, `lib/worktree-provision/`) | hookless (CLI) |
| `proof_capture` | `proof-capture` on PATH (visual proof capture: `run page` makes a PNG with a headless Chromium-family browser, `run tape` makes a GIF with `vhs`; `lib/proof-capture/`, a directory that also runs with no kit file). `$DWARVES_KIT/bin/proof-capture` works with the module off; the toggle only decides the PATH shim | hookless (CLI) |
| `money_gate` | `money-gate` (PreToolUse Edit/Write guard for money-touching edits; inert until you set `MONEY_GATE_REPOS`) | hook |
| `prose_rag` | the `prose-rag` CLI alias over context-kit's `ctx` engine verbs (`lib/prose-rag/`) | CLI |
| `sync` | `board sync` two-way spoke mirror (BACKLOG.md ⇄ Apple Reminders / Notion / Hermes kanban; engine `lib/sync/`, per-repo `.kit.toml [sync]` config), inert without `[sync] sources` | hookless (lib) |

`team_mode` is a reserved, not-yet-installable slot (parked, see [`PHILOSOPHY.md`](PHILOSOPHY.md) "Team mode: parked, not absent"); naming it in `--with` errors on purpose.

**Add a module later:** re-run `bash install.sh --with <module>`; a re-run is additive.

```bash
bash install.sh                         # fresh: spine + board (the core module); a re-run keeps what you have
bash install.sh --with session,stats    # add modules (additive; never un-wires one you already have)
bash install.sh --prune                 # explicit trim: spine only
bash install.sh --prune --with board    # explicit trim: spine + board
```

## Requirements

The bash installer needs `jq` (for the settings merge) and `git`, and refuses to start without them. The plugin path needs neither. `node` is optional: only the `system-design` engine's `--shots` and `test.mjs` use it, and no hook does.

## Option 1: Claude Code plugin (recommended)

In any Claude Code session:

```
/plugin marketplace add consolelabs/devkit
/plugin install kit@devkit
```

That's it. Hooks, commands, agents, and the skill all install automatically. No bash, no `jq`, no symlinks. Updates via `/plugin update kit`.

To get the kit listed on Anthropic's official marketplace (`claude-plugins-official`), submit it via [claude.ai/settings/plugins/submit](https://claude.ai/settings/plugins/submit). One-time manual step; not blocking the self-hosted install above.

## Option 2: Codex, agy, and Devin hook manifests

All three non-Claude runtimes route the 8 shared PreToolUse and Stop guards (`safety-gate`, `ship-gate`, `commit-format`, `board-row-gate`, `batch-debt-warn`, `secrets-guard`, `money-gate`, `anti-rationalization`) through one shared entry, `hooks/anchor-root.sh --runtime <codex|agy|devin> --event <PreToolUse|Stop> <guard>`, with payload normalization in `hooks/entry-normalize.jq`.

### Codex plugin

```bash
codex plugin marketplace add consolelabs/devkit
codex plugin add kit@devkit
bash lib/codex/approve.sh update            # from a devkit checkout: pin the newest release, approve its hooks
```

**Approval and updates.** Codex approves plugin hooks by a hash of the whole plugin folder, and it reinstalls a marketplace that follows a branch at every start. Unpinned, each devkit commit voids all 9 approvals: the guards stop running and every shell command prints `plugin contents changed; hook approval required`. `lib/codex/approve.sh` stops that:

- `approve.sh update [tag|commit]` pins Codex to that commit, reinstalls the plugin, checks it, and approves the hooks in one run. With no argument it takes the newest `v*` tag. Tags up to `v2.4.0` still carry the old marketplace name and are refused; until the next release, use `approve.sh update master`, which pins the commit `master` is at now.
- `approve.sh` checks and approves what is installed. `approve.sh check` changes nothing and exits 0 only when every file matches and every hook is approved.
- On install or reinstall, Codex copies a Git checkout into its cache. Even `git status` can rewrite its index and void all approvals. After verification, `approve.sh` moves the copied `.git` to a unique `.devkit-git-<commit>.<suffix>/.git` under `CODEX_HOME` (default `~/.codex`), prints the path and verifies the remaining files again. Run it after a manual reinstall too. `check` refuses a copy that still has Git metadata. To undo the move, restore the printed directory as `.git` in the same plugin version and restore the matching config backup.
- It refuses when the commit is not on `consolelabs/devkit` master, when an installed file differs from git, or when the folder holds an extra file. It never approves another plugin. After a file refusal, look at the named files, then `codex plugin add kit@devkit` installs a clean copy.
- Two things that Codex and git add on an install are accepted: git's own `hooks/*.sample` files and empty `branches` folder, and the skill file that Codex makes from a plugin command, when its bytes are exactly the ones made from that command file in git. Any other extra file is refused.
- Codex then stays on that commit until you run `update` again, so run it on each machine after a release. Restart open Codex sessions afterwards: a running session keeps the approvals it started with.

**Moving from `dwarves-marketplace`.** An install under the old name does not update in Codex. Codex logs `upgraded marketplace name ... does not match configured marketplace` and stays on the old version, and adding the same repo again only prints `already added` and keeps the old name. Remove the old one first, then add the new one:

```bash
codex plugin remove kit@dwarves-marketplace
codex plugin marketplace remove dwarves-marketplace
codex plugin marketplace add consolelabs/devkit
codex plugin add kit@devkit
bash lib/codex/approve.sh update master
```

The old `[hooks.state."kit@dwarves-marketplace:..."]` entries in `~/.codex/config.toml` do nothing after that and can be deleted.

`hooks/codex-hooks.json` wires all 8 PreToolUse and Stop guards through `hooks/anchor-root.sh --runtime codex --event <PreToolUse|Stop>` and `hooks/entry-normalize.jq`. To review the definitions by hand, open `/hooks` in Codex. Each command pins SHA-256 hashes of `anchor-root.sh`, `entry-normalize.jq`, and the guard script (maintained by `lib/codex/repin.sh`), so changed code fails closed before execution and changes the trust definition when refreshed.

### Antigravity (`agy`) and Devin

The repo ships ready-to-wire manifests for both runtimes: `hooks/agy-hooks.json` (`--runtime agy`) and `hooks/devin-hooks.json` (`--runtime devin`). Neither runtime auto-registers a repo manifest on its own: **the owner must set `DEVKIT_ROOT` to the kit path and register `hooks/agy-hooks.json` in their agy hook configuration or `hooks/devin-hooks.json` in their Devin hook configuration** before hooks enforce. Without that registration, the manifests are inert.

On agy, `bash bin/agent-hooks install --runtime agy` writes the rows and, when Go is installed, compiles the fast gate in `hooks/agy-gate/`. Without Go the same guards run from bash: the answers are equal, only slower. After a `git pull` in the kit folder, run it again; until then the changed guards run from bash. `wrap` does this for you: when it pulls a checkout of the kit repo it runs from, and that checkout is clean and level with origin's default branch, it builds a stale gate again. `agent-hooks check --runtime agy` shows which of the two runs.

### Skills and lifecycle commands for Codex, agy and Devin

Portable skills live in `.agents/skills/` (symlinked from `skills/`). The commands `wrap`, `ship`, `verify`, `docs`, `review`, `retro`, `grill`, `think`, `design`, `debug`, `execute`, `spec`, `spec-critique` and `greenlight`, and the agent `slop-stripper`, also reach these runtimes as thin `kit-<name>` skills (list: `integrations/agent-skills/manifest.tsv`). The other commands and agents remain Claude Code authoring surfaces.

`bash install.sh` links both sets into `~/.agents/skills/`, with or without the Claude Code plugin. A plugin install alone does not create these links.

| Event | What happens to the `kit-<name>` links |
|---|---|
| Install or re-run | Links each `integrations/agent-skills/kit-*/` folder into `~/.agents/skills/`, never into `~/.claude/skills/`. A re-run changes nothing |
| A folder or link there is not the kit's | Prints `[warn]` and leaves it |
| `~/.agents/skills` is the same folder as `~/.claude/skills` | Prints `[warn]` and links no adapter, because Claude Code would list each command twice |
| `git pull` in the checkout | Text updates at once. A new adapter needs one more `bash install.sh` |
| An adapter was removed | The next `bash install.sh` removes the dangling link, if it points into this checkout |
| `bash install.sh --uninstall` | Removes the links that point into this checkout and keeps everything else |

How the adapters work: [`agent-runtimes.md`](agent-runtimes.md#lifecycle-command-adapters-integrationsagent-skills).

## Option 3: Bash installer (maintainer / power path)

Demoted from the default doc path (the first-run flow is plugin-only). Reach for it
only in environments without Claude Code's plugin system (CI, project templates, older Claude Code
versions), or as a kit maintainer:

```bash
git clone https://github.com/consolelabs/devkit.git ~/.claude/devkit
cd ~/.claude/devkit && bash install.sh
```

Needs `jq` and `git` (see Requirements above). No root / no package manager (CI images, locked-down containers): drop a static `jq` binary onto PATH instead, e.g. `mkdir -p ~/bin && curl -fsSL -o ~/bin/jq https://github.com/jqlang/jq/releases/latest/download/jq-linux-arm64 && chmod +x ~/bin/jq && export PATH="$HOME/bin:$PATH"` (pick the asset for your arch). Do not hand-copy the kit's files around a missing `jq`: the settings/hooks merge is the step that arms the guardrails, and a partial copy silently ships without them.

**Hooks arm only in a NEW Claude Code session.** The installer registers hooks in `settings.json`, but a session that was already running (and any single-shot headless run: `claude -p`, CI agents) never re-reads them, so every gate is advisory there: gate-ledger calls still work and record, but nothing blocks. Restart the session after installing; treat headless runs as unguarded by design.

Cloning in place is simplest, but `install.sh` also runs from a checkout anywhere, installing into the canonical `~/.claude/devkit` root (with an automatic backward-compatible `~/.claude/dwarves-kit` symlink for existing installs). To uninstall: `bash ~/.claude/devkit/install.sh --uninstall`.

**What the installer touches, and takes back:**

| Item | Install | `--uninstall` |
|---|---|---|
| `settings.json` | One atomic write per change. An invalid file is refused with exit 1 and left as is | Removes kit hooks, the kit `statusLine`, and the `permissions.deny` rules the kit recorded adding |
| A `permissions.deny` rule you had first, or one with no record (an install older than `INSTALL-MANIFEST`) | Kept | Kept, and named in the output |
| `commands/`, `agents/` | Skips your own file or link under a kit name, with a `[warn]` | Removes kit links and unedited kit copies; your files and edited copies stay |
| `~/.local/bin` CLI shims | Writes one per enabled CLI | Removes the shims that point into this install |
| The directory you run it from | Nothing | Nothing |

`--uninstall` takes no other argument; anything after it exits 64.

`--json` runs the same install or uninstall but writes one AX envelope to stdout instead of the
prose, which moves to stderr:

```
{schema: "devkit.install.<install|uninstall>/1", ok, code, exit_code, state, warnings}
```

`code` is `OK`, `REFUSED` (a `[refused]` line was printed, e.g. the plugin-compat install, which
exits 0 but must not read as success to a caller), or `ERROR` (nonzero exit). `state` echoes the
tagged outcome lines (`ok`, `skipped`, `refused`) plus `mode`, `claude_dir`, `kit_dir`,
`install_mode`, and `enabled_modules`; `warnings` collects the `[warn]` lines and every stderr
line. `--json` composes with `--with`, `--prune`, `--force-both`, and `--uninstall`; a missing
`jq` or `git` still refuses in prose before the envelope machinery engages.

## Pick one (the bash installer is plugin-aware)

The two paths no longer collide. If the plugin is already installed, `install.sh` detects it (`lib/onboard-detect.sh`), says it **refused** to wire hooks, and does a **compat-only** install: it symlinks the `~/.claude/devkit/{lib,WORKFLOW.md,AGENTS.md}` paths (and maintains the `~/.claude/dwarves-kit` compatibility symlink), so docs that call `bash ~/.claude/devkit/lib/<x>.sh` (plain bash, where `${CLAUDE_PLUGIN_ROOT}` is unset) keep resolving, and skips the hook + command registration the plugin already owns. No double-registered hooks. A `--with` on a plugin machine is refused with exit 64 before any write. Wire the bash hooks anyway with `bash install.sh --force-both` (e.g. for the `statusLine` HUD, which the v1 plugin schema does not configure); every hook then fires twice.

**Invocation differs by path:** installed as the plugin, commands are namespaced `/kit:<name>` (e.g. `/kit:spec`); via the bash installer they resolve bare `/<name>` (e.g. `/spec`). The manual uses the plugin form.

## Product name and CLI stability

Reader-facing docs refer to the product as **devkit** (one word, lowercase). Canonical paths use `devkit` with automatic backward-compatible fallbacks to legacy `dwarves-kit` names so existing shell scripts, hooks, and project configs keep working without edits:

| Surface | Canonical spelling (with compat fallback) |
|---|---|
| GitHub repository | `consolelabs/devkit` |
| Plugin and marketplace | `kit`, `devkit`, `kit@devkit` |
| Slash commands | `/kit:*` (for example `/kit:start`, `/kit:spec`, `/kit:ship`) |
| Project and kit config | `kit.toml` (unified), `.kit.toml`, `.kit/` |
| Install and runtime paths | `~/.claude/devkit` (with `~/.claude/dwarves-kit` compat symlink), `~/.config/devkit` (fallback `~/.config/dwarves-kit`), `~/.local/state/devkit`, `~/.cache/devkit` |
| Environment variables | `KIT_*`, `DEVKIT_ROOT`, `DWARVES_*` (compat) |
| Hook banners and traces | `[devkit]` and `[devkit:<name>]` |
| Historical records | Existing `CHANGELOG.md` entries, specs, ADRs, retros, research, and verification records |

<!-- provenance: ADR-0024 -->
