# Agent context: detail moved out of AGENTS.md

`AGENTS.md` loads into every agent session, and so does its Cursor render, so each byte there is paid twice (BLD-01, soft limit 10,000 B for the always-loaded stack). Detail that only some tasks need lives here. Read the section when `AGENTS.md` points at it.

## Enforcement boundary

- **Claude Code** enforces everything (`hooks/hooks.json` / `settings.json`).
- **Codex, Antigravity (`agy`), and Devin** enforce 12 PreToolUse/Stop guards via `hooks/anchor-root.sh --runtime <codex|agy|devin>` (`docs/reference/agent-runtimes.md`).
- **Other runtimes** are **advisory only**.

Layering: `docs/reference/architecture.md` ("Hook fallback layer"), `docs/reference/PHILOSOPHY.md`, `CLAUDE.md`.

## Kit boundaries

- `lib/<subsystem>/` modules, `<subsystem> <verb>`, `stats` read plane, `install.sh --with` (`docs/WORKFLOW.md`, `docs/reference/install.md`).
- `devkit` (process), `learning-kit` (learning), `context-kit` (knowledge tree; ADR-0036).
- `/goal` (`commands/assign.md`): Context = Zone 1, Constraints = CLAUDE.md/AGENTS.md, Rules = Zone 2, Validation = Spec `## Verification`, Done-when = Zone 3 + `## After state`, Pause-if = Zone 4.

## Task loop: one rid

`"$K/lib/gate/gate-ledger.sh" rid` (branch slug; refuses default/detached).

## Done means: understanding axis

**Understanding axis (ADR-0031):** advisory only; never blocks builds.

## New board rows

A new row needs an operator ask or a blocker, and its commit carries `board-row-ok: <reason>`.

## Long background work

One script, explicit shell, start and end lines per step, a time limit; a tool at 0% cpu for minutes means stop and report.

## Fast tests

`tests/test-<name>.sh` runs one suite; regressions go through `tests/run-all.sh --changed --time`.
