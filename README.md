# devkit

[![CI](https://github.com/consolelabs/devkit/actions/workflows/test.yml/badge.svg)](https://github.com/consolelabs/devkit/actions/workflows/test.yml)
[![Version](https://img.shields.io/github/v/tag/consolelabs/devkit?label=version)](https://github.com/consolelabs/devkit/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Multi-Agent](https://img.shields.io/badge/Agents-Claude_Code_%7C_Antigravity_%7C_Codex_%7C_Devin-blue)](docs/guides/runtimes.md)

devkit adds a spec-driven workflow across **Claude Code, Antigravity (Gemini), Codex, and Devin**: you set the goal and the gates, and agents build and fix inside them.
A read-only verifier decides when work is done, so no agent grades its own homework.
Safety is mechanical: bash hooks block a force push, a secret read, or (in an adopted repo) a ship with no proof, and a fix loop stops after two tries and asks you.

![One change moves through think, spec, execute, review, docs, ship, wrap and retro; the verification pipeline and the ship-gate block, the other gates advise](docs/figures/loop.png)

_Figure: one change moves through eight phases; two gates block, the rest advise, and each retro feeds the next think._

## What is new in v2.4.0

- **Multi-agent parity (Claude Code, Antigravity, Codex, Devin):** unified runtime contract (`AGENTS.md`), 12 shared PreToolUse/Stop guards across all four runtimes, generated `kit-<name>` skill adapters under `~/.agents/skills/`, and `wrap` multi-agent parity.
- **Repokit M2 enforced:** unified root `kit.toml` (`[repo]` + `[dev.*]`) replaces split `repokit.toml` / `.kit.toml`, with local `scripts/check.sh`, CI `repokit.yml`, and `pr-merge.sh` door guards.
- **SHA-bound gate and proof ledgers:** every gate record and proof override binds to the exact `HEAD` commit SHA, and push-time checks verify the pushed commit rather than the working tree.
- **AX `--json` envelopes:** structured `devkit.<surface>/1` JSON output (`ok`, `code`, `exit_code`, `state`, `warnings`) across `install.sh`, `classify`, `gate-ledger`, `proof-ledger`, and `wrap scan`.

## Install

### Claude Code plugin

```
/plugin marketplace add consolelabs/devkit
/plugin install kit@devkit
```

### Bash installer (Claude Code, Antigravity, Codex, Devin)

```bash
git clone https://github.com/consolelabs/devkit.git
cd devkit && bash install.sh
```

`install.sh` installs into the canonical `~/.claude/devkit` root (creating an automatic backward-compatible `~/.claude/dwarves-kit` symlink for existing installs) and reads operator config from `~/.config/devkit/` (falling back to `~/.config/dwarves-kit/`). It also links the portable `kit-*` skill adapters into `~/.agents/skills/` for Antigravity, Codex, and Devin.

Open your repo and run `/kit:onboard` (or `kit-onboard` on non-Claude runtimes). It adopts the repo and picks modules, and it previews every write; a decline changes nothing.
Then run `/kit:start` at the top of each session. It reads where the repo stands and names the next command.

See [Install options and modules](docs/reference/install.md) and [Multi-runtime setup](docs/guides/runtimes.md) for install modes, module selection, and runtime manifests.

## Pick your path

| You want to | Read |
|---|---|
| See the whole loop once, start to finish | [`docs/QUICKSTART.md`](docs/QUICKSTART.md) |
| Wire Claude Code, Antigravity, Codex, or Devin | [`docs/guides/runtimes.md`](docs/guides/runtimes.md) |
| Try the kit on a repo, and know what it writes | [`docs/guides/adopt.md`](docs/guides/adopt.md) |
| Ship one change and see what happens when | [`docs/guides/spine.md`](docs/guides/spine.md) |
| Get a change reviewed before it ships | [`docs/guides/review.md`](docs/guides/review.md) |
| Run several pieces of work at once | [`docs/guides/mega-goal.md`](docs/guides/mega-goal.md) |
| Prove an artifact works for a cold reader (docs, a runbook, a spec, an API) | [`docs/guides/gauntlet.md`](docs/guides/gauntlet.md) |
| Land a finished session and clean up | [`docs/guides/wrap.md`](docs/guides/wrap.md) |
| Fix a push that was blocked | [`docs/guides/gates-and-proof.md`](docs/guides/gates-and-proof.md) |
| Hunt a bug | [`docs/guides/debug.md`](docs/guides/debug.md) |
| Contribute to the kit | [`CONTRIBUTING.md`](CONTRIBUTING.md) |

Every guide: [`docs/guides/README.md`](docs/guides/README.md).

You rarely type a command. Say what you want, such as "add a `--version` flag to the CLI", and the kit sizes the work, writes the spec, builds, verifies, and stops only where it needs your call.

## What is in the box

- **Commands.** The `/kit:*` actions for each phase (plus `kit-*` skill adapters for Antigravity, Codex, and Devin). Every command is documented in the [command reference](docs/MANUAL.md#command-reference-the-kit-invokes-these-from-your-intent-you-rarely-type-them).
- **Agents.** Read-only verifiers and reviewers, plus a fix-agent and domain builders. The [agents table](docs/MANUAL.md#agents-dispatched-not-invoked) says who dispatches each.
- **Hooks.** Bash scripts wired into Claude Code events and bridged to Antigravity, Codex, and Devin via `hooks/anchor-root.sh`. A small spine always runs; the rest is opt-in. The full inventory is [`docs/reference/hooks.md`](docs/reference/hooks.md).
- **Skills.** Portable skills under `.agents/skills/` loaded when your intent matches, for example the audit loops. See the [skills roster](docs/reference/skills.md).
- **The bash engine.** Each subsystem is a standalone shell command under `bin/`, for example `bash bin/wrap --help`, `bash bin/board --help`, and `bash bin/precedent find "<query>"`. It runs without an AI harness.

## The learning boundary

This kit owns the first row; the other rows are the kits it hands off to. The decision behind the split is ADR-0036 in devkit.

| Kit | Learner or plane | What it owns | The seam it fills |
|---|---|---|---|
| devkit | the process plane: the system changes | gates, ledgers, the landing step, `reflect`, and the understanding gate (the DEBT record, the nudge, `explain` and `quiz-gate` as entry points that gather the material) | none; it declares the seams the other two fill |
| learning-kit | a human learning: paying an understanding debt, or studying outside material | the `understand` teacher, the `study` lane, the one concept ledger and its flush | `understand.teach`, `wrap.after` |
| context-kit | the knowledge tree a human and an agent share | writing knowledge into the tree and the tree's page contract | `knowledge.root` |

## Who it is for

A lead who hands implementation to contractors on one shared spec, and anyone who spends long days in Claude Code, Antigravity, Codex, or Devin and wants guardrails and a record of what ran.
It is bash and markdown, with no UI and no server. It targets one engineer or one lead with helpers, not teams that need cross-machine orchestration; [`docs/reference/PHILOSOPHY.md`](docs/reference/PHILOSOPHY.md#fit-check-in-plain-terms) says where that line sits.

## Learn more

| Doc | What it holds |
|---|---|
| [`docs/MANUAL.md`](docs/MANUAL.md) | The command reference: every command, agent and recovery path |
| [`docs/reference/workflow-paths.md`](docs/reference/workflow-paths.md) | Every entry point, the flow topology, and the five stages |
| [`docs/guides/runtimes.md`](docs/guides/runtimes.md) | Wiring Claude Code, Antigravity, Codex, and Devin |
| [`docs/reference/install.md`](docs/reference/install.md) | Install layers, the module table, plugin, Codex and bash install |
| [`docs/reference/skills.md`](docs/reference/skills.md) | The skills roster |
| [`docs/reference/project-structure.md`](docs/reference/project-structure.md) | The directory layout |
| [`docs/reference/operations.md`](docs/reference/operations.md) | Testing, CI, the weekly scheduler and external tools |
| [`docs/reference/hooks.md`](docs/reference/hooks.md) | Which hook prints which message, and the knobs that tune it |
| [`docs/reference/architecture.md`](docs/reference/architecture.md) | How the parts fit and how data moves |
| [`docs/SYSTEM-DESIGN.md`](docs/SYSTEM-DESIGN.md) | The design model: use cases, components, flows, state machines |
| [`docs/reference/FEATURES.md`](docs/reference/FEATURES.md) | Generated one-row-per-feature registry |
| [`docs/reference/PHILOSOPHY.md`](docs/reference/PHILOSOPHY.md) | Why the kit is shaped this way, and what it rejects |
| [`CHANGELOG.md`](CHANGELOG.md) | Release history |
| [`CONTRIBUTING.md`](CONTRIBUTING.md), [`SECURITY.md`](SECURITY.md), [`LICENSE`](LICENSE) | Contribute, report a vulnerability, MIT terms |
