# Security and Transparency

What the kit runs on your machine, what it reads and writes, the one network call it makes, and how to turn it off. This file is the plain-language companion to [`SECURITY.md`](../SECURITY.md), which is the disclosure policy. The goal: you should be able to audit everything here yourself with `grep`.

## Hook execution surface

Hooks are bash scripts the agent runtime executes on lifecycle events. Claude Code runs the full roster; Codex, `agy` and Devin run the 9 shared guards through one shared entry.

| Event | What runs | What it does |
|---|---|---|
| `SessionStart` | Context + readiness hooks (Claude Code) | Prints board state, lane hints, drift warnings; reads, never writes, repo files |
| `PreToolUse` | `safety-gate`, `ship-gate`, `secret-guard`, `spec-drift`, policy hooks | Inspect the command the agent is about to run; exit 2 blocks it |
| `PostToolUse` | Format, offload, notify hooks | Formatting and convenience only; never block |
| `UserPromptSubmit` | Anti-rationalization, commit-format hints | Advisory nudges on your prompts |
| `PreCompact` | Snapshot hooks | Back up session state before context compaction |
| `Stop` | Session-end bookkeeping, ship-gate's Stop check | Records outcomes to the ledger |
| `SessionEnd`, `Notification`, `PermissionRequest` | Notification + permission plumbing | Banners, approve flows |

Non-Claude runtimes call `hooks/anchor-root.sh --runtime <codex|agy|devin> --event <PreToolUse|Stop> <guard>`; `hooks/entry-normalize.jq` maps each runtime's stdin payload. The manifests (`hooks/codex-hooks.json`, `hooks/agy-hooks.json`, `hooks/devin-hooks.json`) ship in the repo; Codex pins SHA-256s and needs its hooks approved again after an update (`lib/codex/approve.sh`, which approves only files that match `consolelabs/devkit` master), and `agy`/Devin need an owner-registered `DEVKIT_ROOT`. The full matrix is in `docs/reference/agent-runtimes.md`.

Every hook runs through `hooks/anchor-root.sh`, which skips any hook whose module is off in `kit.toml` (`lib/config/modules.tsv` lists the defaults: the six spine guards are always wired; `board` and `update_check` are core defaults; `session`, `advisor`, `queue`, `stats`, `worktree` and friends are opt-in).

## Local state and XDG paths

| Path | Contents | Written by |
|---|---|---|
| `~/.claude/devkit/` | The installed kit payload (bash scripts, manifests; automatic backward-compatible `~/.claude/dwarves-kit` symlink) | `install.sh` |
| `~/.local/state/devkit/logs/` | Hook run logs (`BLOCKED`/`ALLOWED`, one line per event; falls back to `~/.local/state/dwarves-kit/logs/` if present) | `lib/telemetry/hook-log-dir.sh` |
| `~/.local/state/wrap/locks/<sha1>` | Shared re-entrant per-repo `flock` for `wrap` mutating verbs (`WRAP_LOCK_WAIT_SECS`, default 120) | `lib/wrap/wrap-common.sh` |
| `~/.local/state/wrap/` | Wrap activity log, husks, review snapshots | `lib/wrap/` |
| `~/.agents/skills/kit-*` | Generated skill adapter links for `agy`, Codex, Devin | `lib/registry/agent-skills.sh` |
| .claude/backups/ in your repo | Pre-compact backups | `hooks/pre-compact-backup.sh` |
| Ledger root (`runs/`, `proof-overrides.log`, `completeness.log`) | Append-only gate/proof records for this repo | `lib/gate/gate-ledger.sh`, `lib/gate/proof-ledger.sh` |

Nothing writes outside this list except the agent runtime itself.

## Network and telemetry boundary

There is no analytics, no telemetry, no crash reporting, and no phone-home. The kit makes exactly one outbound call of its own:

- `hooks/kit-update-notice.sh` fetches `https://raw.githubusercontent.com/consolelabs/devkit/master/VERSION`, at most once per 24 hours, purely to print "a newer kit exists". Set `KIT_UPDATE_CHECK=0` to disable it entirely.

Everything else that hits the network is an explicit user-invoked command: `git push`, `gh pr create`, `gh api`. The kit shells out to those on your behalf only inside commands you ran.

You can verify this in one line:

```bash
grep -rn -- 'http' hooks/ lib/ install.sh | grep -v 'raw.githubusercontent.com/consolelabs/devkit/master/VERSION' | grep -v '^[^:]*:[0-9]*:#'
```

The only hits should be comments and the version-check constant.

## Trust boundaries

| Boundary | How it is enforced |
|---|---|
| Merge execution | `merge.command` in `kit.toml` routes merges through `scripts/pr-merge.sh` (checks green, no draft, no conflict); ship-gate has no `--force` bypass and checks `$PHEAD` |
| Proof of done | `proof-ledger check` reads the committed tree only (`$base..$PHEAD`), so an uncommitted "proof" does not count; overrides land as a named line in `proof-overrides.log` |
| Secrets | `hooks/secrets-guard.sh` (PreToolUse) blocks the Read and Edit tools on secret files, and shell commands that print one (`cat .env`, `grep KEY .env.production`). The shell check is best effort: it reads the command text, so a copy of the file (`cp .env x`), a recursive search, `git show`, a script, a program that opens the file itself, or anything after the first 1,000,000 characters of a command gets through; `scripts/secret-scan.sh` fails a PR whose files hold a secret value, with `secret-scan: allow <reason>` for a false positive |
| Tenant/path leaks | The `no-tenant-leak` gate plus `tests/test-no-personal-paths.sh` keep `/Users/...` paths, hostnames and internal tenant names out of this public repo |
| Ledger integrity | `gate-ledger` records are append-only text; Wave 5 binds them to commit SHAs. Today the ledger is authoritative but not tamper-proof: a `Second yes` and review are the human backstop |
| Lane floor | `lane-classify` evaluates `--files` first and fails closed: an unknown or auth/secrets/CI path forces the full lane, not the light one |

Client-side honesty note: ship-gate is a local guard. A determined operator can bypass it (the ledger logs every override); it is designed to catch accidents and enforce process, not to resist a hostile admin of the machine.

## Disable and opt out

| Want | Do |
|---|---|
| Remove everything | `bash install.sh --uninstall` removes owned entries from `settings.json` and the kit payload; leaves anything it did not write |
| Disable one module | Set `false` under `[modules]` in `kit.toml` (`bin/config list` shows names) |
| Disable the version check only | `export KIT_UPDATE_CHECK=0` |
| Silence non-Claude runtime hooks | Remove the manifest registration in that runtime's config |
| Debug what a hook did | `DWARVES_KIT_DEBUG=1` makes hooks verbose on stderr |

If you find something this file did not disclose, that is a bug: file it under the `security` label or follow [`SECURITY.md`](../SECURITY.md) for private reporting.
