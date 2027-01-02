# CLAUDE.md

Project instructions for working on **dwarves-kit itself** (the kit's own repo).

## Project

dwarves-kit is a Claude Code workflow toolkit: hooks, slash commands, subagents, and skills. Spec-driven lifecycle (`/kit:think` → `/kit:spec` → `/kit:execute` → `/kit:review` → `/kit:ship` → `/kit:retro`) with a verification pipeline (one builder → end verifiers → fix-agent retry, max 2). Distributed as a Claude Code plugin and as a bash installer. Maintainer: Han at Dwarves Foundation.

For component fit and data flow, read `docs/reference/architecture.md`. For operator detail per command, how to drive the kit from natural language, and how to recover from hook misbehavior, read `docs/MANUAL.md`. Design rejection rules live in `docs/reference/PHILOSOPHY.md` and are load-bearing.

## Tech stack

| Layer | Choice |
|---|---|
| Hook runtime | bash + jq |
| Distribution | Claude Code plugin (`.claude-plugin/`) + bash installer (`install.sh` + `settings.json`) |
| Tests | bash (`tests/test-hooks.sh` for behavior, `tests/test-meta.sh` for structural integrity) |
| CI | GitHub Actions, macOS + Ubuntu matrix |

Every script must be readable in 30 seconds.

## Commands (for dev on the kit)

```bash
bin/test-affected             # after each edit: only the suites the diff touches
bash tests/run-all.sh         # once, right before the PR: diff-scoped suites + the always-on lints (never --all locally)
bash tests/test-hooks.sh      # hook behavior tests
bash tests/test-meta.sh       # structural integrity tests
bash install.sh               # install into ~/.claude/ (idempotent)
bash install.sh --uninstall   # clean removal
DWARVES_KIT_DEBUG=1 ...       # verbose hook logging on stderr
```

The kit ships its own slash commands (`/kit:start` ... `/kit:retro`). Working on the kit means dogfooding: size the change by `AGENTS.md`. A small one takes its small path; any other gets a spec, the verification pipeline and `/kit:ship`. Commands live in `docs/MANUAL.md`.

## Repository structure

The kit's own board, staging buffer and mega-goals live in the private `dwarves-kit-internal` repo; a maintainer links them in as a local `_meta` symlink, and a public clone has none.

See `docs/reference/project-structure.md` (canonical) and `docs/reference/architecture.md` (component fit).

## Code quality rules

The kit's own dev rules for PRs into dwarves-kit (the same rules ship as the template for downstream projects): no speculative features; no premature abstraction (three sightings before a utility); clarity over cleverness; justify every new dependency; no phantom features; replace, don't deprecate; finish the job (edge cases, cleanup, flag adjacent breakage); verify at every level; bias toward action on reversible choices, ask before interfaces, data models, or architecture.

## Spec location

Specs live at `docs/specs/SPEC-NNN-<slug>.md` from draft to ship, with a `Status:` header (DRAFT / VALIDATED / SHIPPED) tracking state in place.

## Workflow

The operate-contract (read-order, task loop, done-definition, the "Pause if" list) is canonical in [`AGENTS.md`](AGENTS.md), the tool-agnostic front door. Read it first; this file is the Claude-Code layer on top of it.

The kit eats its own dog food. The full lifecycle, the risk-tier lanes, and the gate at each phase boundary live in one place: the [`docs/WORKFLOW.md`](docs/WORKFLOW.md) contract. Read it after `AGENTS.md` and this file. For kit-on-kit work, spec drafts live in `docs/specs/` (see Spec location above).

Hooks fire on Claude Code events automatically; do not call them manually. Debug with `DWARVES_KIT_DEBUG=1`.

## Downstream projects

Do not copy THIS file into another repo. `examples/hello-spec/` shows what a repo on the kit carries: an `AGENTS.md` pointer, a `CLAUDE.md` loader, a WORKFLOW pointer and the proof marker.
