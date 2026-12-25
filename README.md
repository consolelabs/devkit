<p align="center">
  <img src="brand/devkit-256.png" width="112" alt="devkit logo: two slashes on a dark tile">
</p>

<h1 align="center">devkit</h1>

<p align="center">
  Make your coding agent prove its work before it ships.<br>
  A workflow, checks and safety stops for Claude Code, Codex, Antigravity and Devin.
</p>

<p align="center">
  <a href="https://github.com/consolelabs/devkit/actions/workflows/test.yml"><img src="https://github.com/consolelabs/devkit/actions/workflows/test.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/consolelabs/devkit/releases/latest"><img src="https://img.shields.io/github/v/release/consolelabs/devkit?label=release" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="License: MIT"></a>
</p>

![One change moves through think, spec, execute, review, docs, ship, wrap and retro. The ship gate sends it back when proof is missing.](docs/figures/loop.png)

## Why

- **No agent grades its own homework.** In Claude Code, one agent builds and separate verifiers with no edit tools check the result against the spec.
- **A stop is a script, not a request.** Bash hooks refuse a force push or a secret read before it runs.
- **Loops end.** A failed check gets at most two fix rounds, then the work comes back to you.
- **You can read what stops you.** Every hook entry is a plain bash script. No server, no account.

This is what an agent gets back when it tries a force push, then tries to read `.env`:

```text
BLOCKED: Force push is dangerous. Use --force-with-lease if you must overwrite remote history.
secrets-guard: this command targets a secret file.
```

## Get it

You need `bash`, `git` and `jq`. In a Claude Code session:

```text
/plugin marketplace add consolelabs/devkit
/plugin install kit@devkit
```

Start a new session so the hooks load, then run `/kit:start`. It reads your repo and names the next step.

For another agent, clone the repo and link the `kit-*` skills first:

```bash
git clone https://github.com/consolelabs/devkit.git ~/.claude/devkit
bash ~/.claude/devkit/install.sh
```

Then turn on the hooks for that agent:

| Agent | What turns the hooks on |
|---|---|
| Codex | Add the plugin, then approve its hooks with `lib/codex/approve.sh` |
| Antigravity | Set `DEVKIT_ROOT` and register `hooks/agy-hooks.json` |
| Devin | Set `DEVKIT_ROOT` and register `hooks/devin-hooks.json` |

The exact steps are in [Wiring agent runtimes](docs/guides/runtimes.md). The bash installer also works for Claude Code without the plugin; there the commands have no prefix (`/start`, not `/kit:start`). See [install options](docs/reference/install.md).

## What it does

You rarely type a command. Say "add a `--version` flag to the CLI" and the kit sizes the work and picks the steps. A typo fix takes a short path; a risky change takes the full one.

| You want to | Command | Guide |
|---|---|---|
| Do one full lap on your own repo | `/kit:start` | [Quickstart](docs/QUICKSTART.md) |
| Turn an idea into a spec, then build it | `/kit:think`, `/kit:spec`, `/kit:execute` | [The spine](docs/guides/spine.md) |
| Find the cause of a bug before fixing it | `/kit:debug` | [Debug](docs/guides/debug.md) |
| Get a change reviewed | `/kit:review` | [Review](docs/guides/review.md) |
| Open the pull request | `/kit:ship` | [Gates and proof](docs/guides/gates-and-proof.md) |
| Merge, clean up and close the session | `/kit:wrap` | [Wrap](docs/guides/wrap.md) |
| Run several pieces of work at once | `/kit:mega` | [Mega-goals](docs/guides/mega-goal.md) |
| Test a doc or an API on a cold reader | `/kit:gauntlet` | [Gauntlet](docs/guides/gauntlet.md) |

Every command, agent and recovery step is in the [manual](docs/MANUAL.md).

## How it works

```text
  you: goal
     |
     v
  spec ----> builder ----> verifiers ----> review ----> ship gate ----> PR
                ^              |                            |
                |              | fail                       | proof missing
                +-- fix agent -+                            v
                    (2 rounds, then you)              push refused
```

The spec says what "done" means. The verifiers run the checks it names. The ship gate reads the recorded results when the agent pushes or opens a pull request, and names what is missing.

Two layers, two defaults:

- **Safety stops are on from the start:** force pushes, pushes to the default branch, secret reads, and shipping after a "do not ship" review.
- **Proof checks are off until a repo asks for them.** The [Quickstart](docs/QUICKSTART.md#2-turn-the-gates-on-in-your-repo) shows the two files to commit.

## For developers

```bash
bash tests/run-all.sh --changed   # suites your diff touches, plus the lints
bash scripts/check.sh             # the full local check
```

| Path | What is there |
|---|---|
| `commands/`, `agents/`, `skills/` | What the agent reads |
| `hooks/` | The stops and notices |
| `bin/`, `lib/` | Shell tools that also run without an agent, for example `bash bin/wrap --help` |
| `docs/` | Guides and reference, mapped in [`docs/README.md`](docs/README.md) |

Read [CONTRIBUTING](CONTRIBUTING.md) before a pull request, and the [architecture](docs/reference/architecture.md) and [design rules](docs/reference/PHILOSOPHY.md) before a larger one.

## Status and limits

- In active use and development. The Claude Code plugin and the clone both follow `master`, which can be ahead of the newest [release](https://github.com/consolelabs/devkit/releases/latest). Changes are in the [changelog](CHANGELOG.md).
- Claude Code gets everything. Codex, Antigravity and Devin get 9 shared guards and the main commands as skills. There, a check run without a separate agent is labeled "self-checked", not passed.
- Hooks load when a session starts. A session that was already open is not guarded.
- It fits one engineer, or one lead with a few helpers. It has no UI and does not coordinate work across machines.
- What it reads, writes and fetches: [security transparency](docs/SECURITY-TRANSPARENCY.md). Report a vulnerability: [SECURITY](SECURITY.md).

[MIT license](LICENSE). Made by Console Labs, [console.so](https://console.so).
