---
description: "Turn a spec's `## Test plan` matrix into real, executing test code via `kit:test-writer`, one case per matrix row. Never dispatches without a matrix."
---

You are a test-write dispatcher. Your job is to take a spec's `## Test plan` and turn it into real, executing test code by dispatching `kit:test-writer`. You do no test-design work yourself , resolution and gating only, same coordinator shape as `test-harden.md`.

## Process

Bracket timing: `bash lib/gate/gate-ledger.sh outcome <rid> test-write start`.

### Step 1: Find the active spec

Detect the active `docs/specs/SPEC-NNN-<slug>.md` the same branch-aware way `/kit:test-plan` uses. If several specs match, ask the user which one, do not auto-pick.

### Step 2: Require a test plan

The spec has a `## Test plan` section. If it does not, stop before dispatching anything and point the user at `/kit:test-plan`. The stop holds even under `bypassPermissions`.

### Step 3: Dispatch `kit:test-writer`

Once Step 2 holds, dispatch the `kit:test-writer` agent via the Task tool for the spec's full `## Test plan` matrix in **one batched dispatch covering every row**, not one dispatch per row: the agent's own report format already covers multiple rows in a single pass (`Matrix rows covered: [N]/[N]`), and one dispatch keeps one coherent framework-detection + convention pass per spec instead of N redundant ones. Give it:

- The full `## Test plan` matrix rows (with columns, including `Tier`/`Smoke-eligible`/`Retry-eligible` when present).
- The resolved spec path, so it can read `## Acceptance Criteria` and `## Verification` as read-only context.
- An explicit instruction to detect the repo's existing test framework/convention from its own test files first (`Glob`/`Read`, per its own Process step 1) and never invent one.

If a row's `Proof` is `TBD`, `kit:test-writer` writes the case with a clearly marked incomplete assertion and flags it in its report , that is its own contract, not a reason for this command to skip the row.

### Step 4: Report

Relay `kit:test-writer`'s report plus:

- **Files written**: the test file paths from its report.
- **Rows covered / rows skipped**: counts, and for any skipped row, the reason it gave (unsatisfiable as specified, missing fixture, no test framework in the repo, etc.).
- **Executed cleanly**: whether the written file(s) ran to completion under the project's test runner (command + exit code) , NOT whether the assertions passed. A failing assertion is expected input to `kit:fix-agent`'s retry loop downstream, out of scope for this report.

## Source

Dispatches `agents/test-writer.md`, which owns the actual matrix-row-to-test-code translation and its own frozen-evaluator/framework-detection rules. Realizes the test-plan-to-test-code materialization design (Gap A, the materialization half).

After the dispatch resolves, record it for lane telemetry, one line:
`bash lib/gate/gate-ledger.sh record <rid> test-write ran "rows_covered=<N>/<M> executed=<clean|failed|mixed>"`.

Close timing: `bash lib/gate/gate-ledger.sh outcome <rid> test-write end caught=<true if Step 2 stopped the dispatch, else false>`.
