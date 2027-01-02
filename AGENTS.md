# AGENTS.md: the operating layer

Four-zone operate-contract. `$K` = `${DEVKIT:-${DWARVES_KIT:-$HOME/.claude/devkit}}`.

## Enforcement boundary

**Claude Code** enforces everything. **Codex, Antigravity (`agy`), and Devin** enforce 8 PreToolUse/Stop guards via `hooks/anchor-root.sh --runtime`; other runtimes are **advisory only**.

## 1. Read in this order

1. `AGENTS.md`
2. `CLAUDE.md`
3. Not for a small change: the active `docs/specs/SPEC-NNN-<slug>.md`, `docs/reference/architecture.md`, `docs/reference/data-flow.md`, `docs/WORKFLOW.md` ("Mega-goal delegate execution")

## 2. Task loop

**Small change (the default).** Up to 200 changed lines, an outcome you can check, and none of these risks: auth, hooks, money, deletion, secrets, migration, CI, kit config. Do it in this session: no spec, no ledger rows, no `/kit:` command, no builder subagent.

1. Write a failing test for each rule in the task, keep the output, make the change, run the affected tests.
2. Dispatch one `kit:small-reviewer` with the task text and the base commit. Fix what it proves, rerun those tests. Docs only: skip this step, run the commands the text names.
3. Commit on a branch; `"$K/lib/gate/battery-gate.sh" .` must print `SKIP` (its review pass comes at merge, not here). Push, open the PR with `## Proof`: `Commit:`, `Command:`, `Exit:`, `Output:`, then `Negative control:` with step 1's `Exit:` and `Output:`, then `Rollback:`. The gate reads these words.

Leave this path when it prints `RUN` or `SPLIT`, one of those risks shows up, or a design question is open. A repo whose `.kit.toml` sets `[lanes] default = "normal"` skips it. An optional argument, a bug fix or a docs section is small, also in a public function.

**Everything else.** Design -> `/kit:think` -> `/kit:design`; a bug with no known cause -> `/kit:debug`.

1. Take the handed task or `"$K/lib/board/backlog.sh" next`.
2. `"$K/lib/classify/task-type-classify.sh" classify "<task>"`, `/kit:grill` (`gate-ledger.sh record <rid> grill ran|skipped "<reason>"`), then `Done =` from `"$K/lib/gate/proof-gate.sh" contract "<task>"`.
3. Read the spec, implement the minimal diff, run its `## Verification`.

- **Show the road, then your position on it:** `"$K/lib/gate/gate-ledger.sh" plan|progress|record` (`HOOK-ENFORCED` at ship); `review-team` for `lib/`, `hooks/`.
- **Pre-code spec/ADR critique:** `full` lane and critique-path changes: one fresh, different-model-family critique before code (`spec-critique` in `docs/WORKFLOW.md`; `tiny`/`small`/`normal`/`bug`/`backfill` exempt).

## 3. Done means

Every check you name ran; the proof shows its `Output:` or an image, never words alone. Off the small path also: AC met against `Done =`, review recorded.

- **Commit:** conventional, <=72 chars, no spec/ticket IDs in subject (`commit-format`).
- **Deployable-done:** `stateful` diffs (`proof-ledger.sh classify`) owe `deploy-proof` + `UAT` (`proof-ledger.sh check`); other work unchanged.

## 4. Pause if (ask a human)

Stop before:
- **Architecture direction** (new component, interface/data-model shape).
- **Source-of-truth hierarchy** (canonical files disagree).
- **Validation removal** (weakening/deleting a test, hook, or guardrail).
- **Risk-classification change** (lighter lane or dropped phase).
- **Privacy / security** (secrets, credentials, access scope, outbound data).
- **Shared machines** (restarting or reconfiguring one; stop at the first authentication failure and report).

## Self-intro

`/kit:` commands and dispatched agents open once with `[kit:<name>] <one-line purpose>` (`docs/MANUAL.md`).

## More detail

Rid, module layout, three kits, new board rows, long background work, the `/goal` zone map, understanding axis: `docs/team/agent-context.md`.

## Contributor harness

Rules, reasons, scripts: `docs/team/TEAM-WORKFLOW.md` (BLD-01, BLD-02, BLD-03, BLD-04, BLD-06, BLD-07, BLD-08, CI-01, CI-05, DSN-01, DSN-02, IDEA-01, MRG-01, MRG-02, MRG-03, MRG-04, MRG-06, PLAN-01, PLAN-04, REL-01, REL-02, REL-04, VER-01, VER-02, VER-03, VER-04, VER-05, VER-06).

| Door | Paths | Second yes |
|---|---|---|
| Core gates | `hooks/`, `lib/gate/`, `install.sh`, `SECURITY.md`, `LICENSE` | `@consolelabs` |

<!-- provenance: SPEC-070, SPEC-063, ADR-0031, SPEC-128, SPEC-129, SPEC-132 -->
