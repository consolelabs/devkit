# AGENTS.md: the operating layer

Four-zone operate-contract. `$K` = `${DEVKIT:-${DWARVES_KIT:-$HOME/.claude/devkit}}`.

## Enforcement boundary

**Claude Code** enforces everything. **Codex, Antigravity (`agy`), and Devin** enforce 12 PreToolUse/Stop guards via `hooks/anchor-root.sh --runtime`; other runtimes are **advisory only**. Layering: `docs/reference/architecture.md` ("Hook fallback layer").

## 1. Read in this order

1. `AGENTS.md`
2. `CLAUDE.md`
3. Active `docs/specs/SPEC-NNN-<slug>.md` (`## Verification`, `## After state`)
4. `docs/reference/architecture.md`, `docs/reference/data-flow.md`, `docs/WORKFLOW.md` ("Mega-goal delegate execution")

## 2. Task loop

Smallest verifiable increment, verified locally, committed. Routing: design -> `/kit:think` -> `/kit:design`; bugs -> `/kit:debug`.

0. **Take work.** Handed task or `"$K/lib/board/backlog.sh" next`. New rows need operator ask or blocker (`board-row-ok: <reason>`).
1. **Classify & gate.** `"$K/lib/classify/task-type-classify.sh" classify "<task>"`; `/kit:grill` (tiny exempt), log `"$K/lib/gate/gate-ledger.sh" record <rid> grill ran|skipped "<reason>"`; `Done =` via `"$K/lib/gate/proof-gate.sh" contract "<task>"`.
2. **Read spec**, implement minimal diff, verify locally (`## Verification`), never claim unrun checks.
3. **Commit:** conventional, <=72 chars, no spec/ticket IDs in subject (`commit-format`; `ship-gate`, `push-to-main`).

- **Show the road, then your position on it:** `gate-ledger.sh plan|progress|record|descent|outcome` (`HOOK-ENFORCED` at ship); `review-team` (`lib/`, `hooks/`); `battery-gate.sh`; `spec-next.sh reserve`; `proof-table-gen.sh` (`docs/WORKFLOW.md`, `docs/verification/README.md`).
- **Pre-code spec/ADR critique:** `full` lane and critique-path changes require one fresh-context, different-model-family adversarial critique before code dispatch (`spec-critique` in `docs/WORKFLOW.md`; `tiny`/`normal`/`bug`/`backfill` exempt).

## 3. Done means

AC met, verifier ran check against `Done =`, review recorded, proof captured (`Output:` or image; `ship-gate` refuses words alone).

- **Fast tests:** inner loop `bin/test-affected` after each edit; one `tests/run-all.sh --changed --time` right before PR open (it adds the always-on lints; CI runs it again); never `--all` locally (`docs/reference/operations.md`).
- **Deployable-done:** `stateful` diffs (`proof-ledger.sh classify`) owe `deploy-proof` + `UAT` (`proof-ledger.sh check`); inert/library/refactor/docs unchanged.

## 4. Pause if (ask a human)

Stop before:
- **Architecture direction** (new component, interface/data-model shape).
- **Source-of-truth hierarchy** (canonical files disagree).
- **Validation removal** (weakening/deleting a test, hook, or guardrail).
- **Risk-classification change** (lighter lane or dropped phase).
- **Privacy / security** (secrets, credentials, access scope, outbound data).
- **Shared machines** (restarting or reconfiguring one; stop at the first authentication failure and report).

Long background work: one script, explicit shell, start and end lines per step, a time limit; a tool at 0% CPU for minutes means stop and report.

## Self-intro

`/kit:` commands and dispatched agents open once with `[kit:<name>] <one-line purpose>` (`docs/MANUAL.md`).

## More detail

Rid, module layout, the three kits, the `/goal` zone map, understanding axis: `docs/team/agent-context.md`.

## Contributor harness

Mirrored in `docs/team/TEAM-WORKFLOW.md` (BLD-01, BLD-02): `scripts/doctor.sh --fix` (BLD-07), `scripts/check.sh` (VER-01, BLD-06, CI-01, CI-05), templates/proof/PRs (PLAN-01, PLAN-04, VER-02, VER-03, VER-04, VER-05, VER-06, MRG-01, MRG-02), `scripts/pr-merge.sh` (BLD-03, MRG-03, MRG-04, MRG-06), lessons/Cursor/docs/release (BLD-04, BLD-08, IDEA-01, DSN-01, DSN-02, REL-01, REL-02, REL-04).

| Door | Paths | Second yes |
|---|---|---|
| Core gates | `hooks/`, `lib/gate/`, `install.sh`, `SECURITY.md`, `LICENSE` | `@consolelabs` |

<!-- provenance: SPEC-070, SPEC-063, ADR-0031, SPEC-128, SPEC-129, SPEC-132 -->
