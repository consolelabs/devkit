---
title: Feature registry
status: GENERATED projection
generator: lib/registry/feature-registry.sh
---

# Feature registry

GENERATED , do not hand-edit. Regenerate: `bash lib/registry/feature-registry.sh generate`. One row per live feature; freshness pinned by `tests/test-meta.sh` and refused pre-push by `hooks/ship-gate.sh`, both through `feature-registry.sh check`. Trigger classes per `docs/reference/workflow-paths.md` section 1: `[H]` human-typed, `[H/I]` human-or-intent, `[I]` intent-read, `[E]` event-fired, `[D]` dispatched, `[V]` lib verb declared by a `# kit-verb:` header line. Dispatched-by is an exact-token grep over `commands/*.md` + `skills/*/SKILL.md` (skill dispatchers marked `(skill)`); `-` means no reference found. Spec and test refs are not committed, because every PR that added a test or a spec rewrote other rows and collided with its neighbours; print them on demand with `bash lib/registry/feature-registry.sh refs`.

## Commands

| Command | Trigger | Description |
|---|---|---|
| `/kit:absorb` | `[H/I]` | Maintainer-only: audit the kit's upstream sources (Credits drift + seed-rescan) and draft a dated, proposal-only absorption report. Does no… |
| `/kit:adopt` | `[H/I]` | Adopt a repo into the devkit operate-contract: write the AGENTS.md pointer (never over a repo's own file), CLAUDE.md loader, WORKFLOW point… |
| `/kit:assign` | `[H/I]` | Turn a backlog item (ID-NNN) into a scoped goal draft and route it into the right WORKFLOW lane. Writes .claude/goals/, never executes. |
| `/kit:battery` | `[H]` | Alias for /kit:final-review. |
| `/kit:debug` | `[H/I]` | Systematic debug loop: root cause before any fix. Four phases, an evidence ledger, the 3-fix architecture wall. Use for any bug, defect, re… |
| `/kit:design` | `[H/I]` | Opt-in interactive solution-design beat between /think and /spec. Use when the operator wants to shape HOW to build after the idea passed /… |
| `/kit:devs-team` | `[H/I]` | Parallel multi-lens critique of a solution design (the active spec if present, else the decision brief). Dispatches 5 engineering lenses, m… |
| `/kit:dispatch` | `[H/I]` | Fire several disjoint VALIDATED specs concurrently, each in its own worktree, then converge. Cross-goal fan-out behind a disjointness gate … |
| `/kit:docs` | `[H/I]` | Update all project documentation to match the current codebase. Cross-references the diff against every doc file and fixes drift. |
| `/kit:draft-agent` | `[H/I]` | Meta-agent agent-builder. From a one-line description, generates a new subagent definition OR a mega-goal sub-goal file and (by default) in… |
| `/kit:execute` | `[H/I]` | Whole-spec execution with verification. Dispatches one builder for the whole spec, verifies every task's criteria once at the end, retries … |
| `/kit:explain` | `[H/I]` | Turn a merged change into a literate-diff explainer a human READS: background -> goal + intuition -> prose-ordered diff -> diagram. Grounds… |
| `/kit:feature-map` | `[H/I]` | Build or refresh a source-cited, agent-checkable feature inventory for ANY target project: per-module spec + a top-level checklist. Works s… |
| `/kit:final-review` | `[H/I]` | Independent final review for a finished branch: fresh-context acceptance verifier that RE-EXECUTES verification commands, multi-lens review… |
| `/kit:gauntlet` | `[H/I]` | Probe-convergence engine: a bounded-revise loop that converges an ARTIFACT (docs, a runbook, a spec, an API surface) toward a FIXED OUTCOME… |
| `/kit:greenlight` | `[H/I]` | Post-push CI-green lane: snapshots an open PR's checks via gh, classifies each failure real vs flaky, fixes real ones via the kit:fix-agent… |
| `/kit:grill` | `[H/I]` | Universal intake interview: one type-shaped question at a time, each with a recommended answer, until the task is understood. Answers are w… |
| `/kit:kit-health` | `[H/I]` | Run a self-assessment of the kit against its own philosophy. Checks file count, hook performance, source citations, and structural health. |
| `/kit:mega` | `[H/I]` | Turn a multi-objective destination into a sequenced roadmap of dependent sub-goals: decompose, front-load every clarification once, set the… |
| `/kit:next` | `[H/I]` | Pick up the next undone task from the spec. Loads context, shows acceptance criteria, lets you drive the implementation. |
| `/kit:onboard` | `[H/I]` | Guided first-run: detect the install mode, offer /kit:adopt, pick modules, capture the consumer knobs, disclose the plugin-path gaps honest… |
| `/kit:pitch` | `[H/I]` | Assemble an outward buy-in doc from what a gated run already produced: the spec, proof-of-done, implementation-notes, and the ledger's gril… |
| `/kit:prototype` | `[H/I]` | Opt-in throwaway-spike beat beside /kit:design. Builds throwaway code answering ONE design question: a hand-driven logic/state model TUI, o… |
| `/kit:quiz-gate` | `[H/I]` | The ★-tap NUDGE before merging a significant+worthy gate PR: a 5-question quiz built from the ACTUAL diff+tests, handed to the configured… |
| `/kit:retro` | `[H/I]` | Run a retrospective after shipping. Captures what worked, what didn't, and action items for the next cycle. Outputs to docs/retro/RETRO.md. |
| `/kit:review-team` | `[H/I]` | Parallel code review with 3 specialist lenses plus the kit-default kit:advisor extra lens: security, architecture, and test-coverage lenses… |
| `/kit:review` | `[H/I]` | Paranoid code review. Security, architecture, regressions, missing tests, edge cases. Produces actionable TODOS. |
| `/kit:ship` | `[H/I]` | Ship: review gate, tests, version bump, changelog, conventional commit, docs update, PR. Complete pipeline from done to merged. |
| `/kit:spec-critique` | `[H/I]` | Adversarial review of a spec before implementation. 7 specialist lenses attack the spec from different angles (6 advisory, 1 blocking on th… |
| `/kit:spec-validate` | `[H]` | Alias for /kit:spec-critique. |
| `/kit:spec` | `[H/I]` | Generate a development spec from a feature idea or decision brief. Creates docs/specs/ with structured requirements. |
| `/kit:start` | `[H/I]` | Detect project state and suggest the right next command. The entry point for any session. |
| `/kit:test-plan-review-team` | `[H/I]` | Parallel multi-lens adversarial critique of a spec's ## Test plan, with a bounded revise loop. Dispatches 6 test-design lenses, merges find… |
| `/kit:test-plan` | `[H/I]` | Derive a test-case coverage matrix from a spec's acceptance criteria before /kit:execute. Writes a `## Test plan` section into the active s… |
| `/kit:test-write` | `[H/I]` | Turn a SOLID-verdict `## Test plan critique` into real, executing test code via `kit:test-writer`, one case per matrix row. Never dispatche… |
| `/kit:think` | `[H/I]` | Challenge an idea before writing any spec. 6 forcing questions that reframe the product. Use when the operator brings a new idea, feature, … |
| `/kit:ui-design` | `[H/I]` | Downstream UI-design loop: write a structured ## UI design brief, delegate generation to the external frontend-design skill, critique via /… |
| `/kit:verify` | `[H/I]` | Re-run the test levels (kit:task-verifier + kit:integration-verifier + kit:acceptance-verifier, + kit:system-verifier with --full) on the c… |
| `/kit:visual-team` | `[H/I]` | Parallel multi-lens critique of a visual/UI design. Dispatches 5 design lenses, merges findings, reports a verdict. Report-only, downstream… |
| `/kit:wayfind` | `[H]` | Plan work too big for one session as a shared decision map: map.md + typed decision tickets in the mega-goal folder, resolved one per sessi… |
| `/kit:wrap` | `[H/I]` | The session-scoped landing step after ship: flips board rows, merges green PRs, checks deploys, tidies worktrees, prints the skim-first rep… |

## Agents

| Agent | Trigger | Dispatched by | Description |
|---|---|---|---|
| `acceptance-verifier` | `[D]` | execute, final-review, verify | Dynamically executes the active spec's acceptance criteria via its `## Verification` section and reports whether the build actually satisfi… |
| `advisor` | `[D]` | final-review, mega, review-team +more | The single cross-cutting generic review lens. Two modes at the final integration/UAT boundary -- critique (uniform lens on top of the per-p… |
| `agent-effectiveness` | `[D]` | draft-agent, loop-engineering (skill) | Validates an agent definition's EFFECTIVENESS (not just structure) across four lenses -- tools minimal-yet-sufficient, description triggers… |
| `api-reviewer` | `[D]` | final-review, review-team | Reviews a diff through the API-CONTRACT lens only (breaking changes, versioning, request/response schema, error codes, backward compat, ide… |
| `audit-scanner` | `[D]` | backlog-audit (skill), ci-drift (skill), doc-audit (skill) +more | Shared read-only Tier-2 evidence scanner for audit loops (doc-audit, topology-drift, ci-drift, backlog-audit, web-drift, repo-audit, gauntl… |
| `break-it` | `[D]` | final-review | The adversarial prober lens -- hunts a concrete INPUT or CALL SEQUENCE the green suite does not constrain that changes behavior without fai… |
| `brief-reviewer` | `[D]` | think | Statically reviews a design brief or requirement (DECISION-BRIEF.md, a spec's Problem/Context section, or an equivalent requirement doc) fo… |
| `claim-verifier` | `[D]` | - | Adversarially verifies an ARBITRARY free-text claim before it is trusted -- N independent skeptics REFUTE it (default-refute, fail-closed) … |
| `code-reviewer` | `[D]` | devs-team, final-review, review-team +more | Focused code reviewer. Dispatched with a specific lens (security, architecture, or test-coverage). Read-only. Used by /review-team for para… |
| `data-etl-worker` | `[D]` | - | Implements a data pipeline/transform task, extract/transform/load, parsing, dedup, normalization. Write-capable; prefers DuckDB SQL for the… |
| `db-migration-worker` | `[D]` | execute | Implements a schema migration task, the up migration plus its reverse/rollback, backfill, and index changes. Write-capable. Dispatched by /… |
| `devops-triage` | `[D]` | - | Triages a production error alert (service, error sample, optional deploy sha) into a bounded root-cause verdict from Cloudflare Workers Log… |
| `doc-verifier` | `[D]` | docs, draft-agent, execute +more | Verifies that documentation matches the code. Dispatched by /docs after it updates docs, before the commit. Read-only -- cannot edit docs o… |
| `fix-agent` | `[D]` | debug, dispatch, execute +more | Applies targeted fixes based on feedback from kit:task-verifier or the other end verifiers (integration, acceptance). Scoped to specific fi… |
| `frontend-reviewer` | `[D]` | final-review, review-team | Reviews a diff through the FRONTEND lens only (a11y/ARIA, semantic HTML, focus/keyboard, state handling, responsive/viewport, color-only si… |
| `infra-reviewer` | `[D]` | final-review, review-team | Reviews a diff through the INFRA lens only (deploy/rollback safety, CI/CD config, container/IaC least-privilege, secret handling, idempoten… |
| `integration-verifier` | `[D]` | execute, verify | Verifies that the tasks of a completed build actually wire together. Dispatched once at /execute Step 4 for multi-task specs. Read-only -- … |
| `meta-agent` | `[D]` | draft-agent | Drafts agents. From a one-line description, drafts a subagent definition OR a mega-goal sub-goal file matching the kit's frontmatter + stru… |
| `performance-reviewer` | `[D]` | final-review, review-team | Reviews a diff through the PERFORMANCE lens only (hot paths, N+1, allocations, caching, latency, complexity). Read-only. Dispatched by /kit… |
| `recheck-verifier` | `[D]` | execute | Fresh-context re-audit of a right-arm verifier's PASS (kit:task-verifier / kit:integration-verifier / kit:acceptance-verifier / kit:system-… |
| `research-architecture` | `[D]` | spec | Maps architecture patterns and conventions in an existing codebase. Dispatched by /spec for brownfield projects. Read-only. |
| `research-context` | `[D]` | spec, test-plan | Quick brownfield orientation for a target area (endpoints, data models, UI, test coverage, recent history) -- capped at 80 lines, throwaway… |
| `research-features` | `[D]` | feature-map | Deep, uncapped, source-cited feature inventory for one module of a target project -- every entry point gets a file:line citation and a beha… |
| `research-pitfalls` | `[D]` | spec | Finds landmines and risks in a codebase area before new work begins. Dispatched by /spec for brownfield projects. Read-only. |
| `research-stack` | `[D]` | spec | Maps the technology stack of an existing codebase. Dispatched by /spec for brownfield projects. Read-only. |
| `responding-to-review` | `[D]` | greenlight, review-team | Responds to code review feedback with technical rigor, not performative agreement. Verifies before implementing. Pushes back when reviewer … |
| `security-reviewer` | `[D]` | final-review, review-team | Deep security review of code changes. Read-only. Dispatched by /review-team for focused security analysis. More thorough than /review's bui… |
| `slop-stripper` | `[D]` | execute, review-team, ship | Behavior-preserving AI-slop strip pass. Given a base ref, strips branch-introduced slop (redundant comments or docstrings, unused code, ove… |
| `system-verifier` | `[D]` | verify | Runs the whole assembled project's test suite end to end as the dynamic right-arm mirror of the design phase. Fills the agent-less System-t… |
| `task-verifier` | `[D]` | debug, dispatch, docs +more | Verifies a completed task against its spec acceptance criteria. Callers invoke it per task or, under /kit:execute, once over every task of … |
| `test-writer` | `[D]` | test-write | Turns a reviewed test-plan coverage matrix into runnable test code, one case per row, in the repo's test framework. Write-capable. Dispatch… |
| `ui-acceptance-verifier` | `[D]` | final-review, kit-health | Drives a PR preview through its acceptance criteria via `lib/ui-verify/run.mjs`, returning per-criterion PASS / FAIL / NO-CHECK in the `kit… |

## Skills

| Skill | Trigger | Description |
|---|---|---|
| `backlog-audit` | `[I]` | Use to audit a repo's `_meta/BACKLOG.md` Active queue against reality (formerly backlog-reconcile), "audit the backlog", "reconcile the boa… |
| `backlog-reconcile` | `[H]` | Alias for kit:backlog-audit. |
| `ci-drift` | `[I]` | Use for the whole-estate CI audit, "audit the CI", "are the runners clean", "check the release pipeline", "ci drift", "stale workflows / se… |
| `doc-audit` | `[I]` | Use for the whole-estate doc audit (formerly doc-drift), "run the doc-audit loop", "audit the docs against the code", "are the docs still t… |
| `doc-drift` | `[H]` | Alias for kit:doc-audit. |
| `gauntlet-proof-audit` | `[I]` | Use to audit the gauntlet records, "are the ROUNDS.md records honest", "verify the proof corpus", "check each run record against its eviden… |
| `get-api-docs` | `[I]` | Fetch curated API documentation using Context Hub (chub) before coding against an external API. Use when calling a third-party API (Stripe,… |
| `loop-engineering` | `[I]` | Use to design or add a bounded loop to the kit's SDLC orchestration ("design a new loop", "is this worth a loop"), or for Karpathy loop / a… |
| `memory-tidy` | `[I]` | Use when auditing, consolidating, or cleaning a repo's .claude/memory store, "dọn memory", "memory tidy", the biweekly memory audit, dupl… |
| `no-prose` | `[I]` | Audit agent-facing markdown by bytes, replace enforceable prose with checks and negative controls, and run optional blinded A/B/C ablation. |
| `observe` | `[I]` | Query and render the kit's control plane (fleet runs, spend, debt; backed by lib/bench) from an agent session. Use for fleet runs, gate ver… |
| `repo-audit` | `[I]` | Use for the whole-repo decay audit (formerly repo-hygiene), "run the repo-audit loop", "what has rotted in this repo", "is anything mis-she… |
| `repo-hygiene` | `[H]` | Alias for kit:repo-audit. |
| `skill-review` | `[I]` | Review and promote skill drafts staged by skill-curator. Use for /skill-review, "review my skill drafts", "promote a staged skill". Lists s… |
| `stats` | `[I]` | Query or render ledger state and propose backlog rows off anomalies -- "show me the ledger state", "my waived gates", "telemetry", "token c… |
| `system-design` | `[I]` | Own docs/SYSTEM-DESIGN.md, its format, per-feature updates, and rendering as a UML drawing set with base-ref deltas marked new / changed / … |
| `topology-drift` | `[I]` | Maintainer-only. Use to audit THIS KIT's OWN feature estate against its path map, "run the topology-drift loop", "feature inventory drift".… |
| `web-drift` | `[I]` | Use for the live-website agent-readiness audit, "run the web-drift loop", "web drift sweep", "check the public sites". NOT for checkout doc… |

## Hooks

| Hook | Trigger | Event | Description |
|---|---|---|---|
| `anchor-root.sh` | `[E]` | - | cd to the repo (or worktree) root, then run the given hook command, unless the hook's module is off. |
| `anti-rationalization.sh` | `[E]` | Stop | Stop hook that blocks Claude from declaring work done while rationalizing incomplete work or guess-fixes. |
| `auto-format.sh` | `[E]` | PostToolUse | PostToolUse hook that runs the matching formatter after every file write or edit, idempotent and never blocking. |
| `backlog-stage.sh` | `[E]` | SessionEnd+SessionStart | SessionEnd hook that stages work-items from the session into a staging file, never onto the board. |
| `batch-debt-warn.sh` | `[E]` | PreToolUse | Advisory PreToolUse hook that warns when a session merges a second PR with no lane START in the gate ledger. |
| `board-row-gate.sh` | `[E]` | PreToolUse | PreToolUse hook that blocks a git commit adding a new board row unless the message carries a board-row-ok line. |
| `citation-guard.sh` | `[E]` | Stop | Stop hook that flags file:line citations in the final message that do not resolve; strict mode blocks the stop. |
| `codebase-index.sh` | `[E]` | SessionStart | Opt-in SessionStart hook that keeps the current repo indexed in codebase-memory-mcp for structural queries. |
| `commit-format.sh` | `[E]` | PreToolUse | PreToolUse hook that blocks git commit subjects lacking a Conventional Commits type, over 72 chars, or carrying spec markers. |
| `context-budget.sh` | `[E]` | UserPromptSubmit | UserPromptSubmit hook that warns once per threshold once live context passes an absolute token budget. |
| `context-hints.sh` | `[E]` | UserPromptSubmit | UserPromptSubmit hook that injects temporal and keyword skill hints into the prompt context. |
| `context-readiness.sh` | `[E]` | SessionStart | SessionStart hook that checks project readiness and injects spec, board state and the next step into context. |
| `harvest.sh` | `[E]` | PreCompact+SessionEnd | hook that stages session learnings on PreCompact (no flag) and a LAB_LOG draft on SessionEnd (--lab-log); always exits 0. |
| `intake-sweep.sh` | `[E]` | - | sweeps a consumer's declared "review later" sources into the backlog staging file; config-gated no-op. |
| `kit-update-notice.sh` | `[E]` | SessionStart | SessionStart (startup only) hook: tell the user when a newer kit release exists. |
| `money-gate.sh` | `[E]` | PreToolUse | PreToolUse hook that logs edits touching money or auth terms in MONEY_GATE_REPOS and asks for confirmation only when MONEY_GATE_STRICT is s… |
| `notification.sh` | `[E]` | Notification | Notification hook that sends an async desktop notification when Claude finishes or needs input. |
| `output-offload.sh` | `[E]` | PostToolUse | PostToolUse hook that writes oversized tool output to a file and injects a terse pointer into context. |
| `permission-auto-approve.sh` | `[E]` | PermissionRequest | PermissionRequest hook that auto-approves a Bash command only when it is confirmed single, simple and read-only. |
| `post-compact-reinject.sh` | `[E]` | SessionStart | SessionStart hook (matcher compact) that re-injects the critical project rules compaction strips from context. |
| `pre-compact-backup.sh` | `[E]` | PreCompact | PreCompact hook that saves a structured snapshot of the session before auto-compaction. |
| `prose-rag.sh` | `[E]` | UserPromptSubmit | UserPromptSubmit shim that injects prior-note recall when PROSE_RAG_INJECT=1; dormant otherwise. |
| `safety-gate.sh` | `[E]` | PreToolUse | PreToolUse hook that blocks destructive deletes, direct pushes to main or master, and force-pushes. |
| `secrets-guard.sh` | `[E]` | PreToolUse | PreToolUse hook that blocks the agent from reading secret files, with the path canonicalized first. |
| `ship-gate.sh` | `[E]` | PreToolUse | PreToolUse hook that refuses a push onto a default branch, or a push or PR when the spec lane has a required gate with no ran or override e… |
| `slop-cleaner.sh` | `[E]` | Stop | Stop hook that nudges, never blocks, on bloat signals in recently modified source files after long sessions. |
| `spec-drift-guard.sh` | `[E]` | PreToolUse | PreToolUse hook that warns, never blocks, when a newly written file is not referenced by the active spec. |
| `statusline.sh` | `[E]` | StatusLine | StatusLine script that renders model, git branch, context usage percent, session cost and thinking mode. |
| `tool-policy-guard.sh` | `[E]` | PreToolUse | PreToolUse hook enforcing the tool-choice policy. |

## Verbs

| Verb | Trigger | Source | Description |
|---|---|---|---|
| `adopt pointer` | `[V]` | `lib/adopt.sh` | inject the small AGENTS.md pointer, proof marker and CLAUDE.md loader into a target repo, hash-safe and idempotent |
| `board state-check` | `[V]` | `lib/board/state_check.py` | validate the stored state values of a repo's own registry file; block new drift at commit, report existing drift |
| `board work` | `[V]` | `lib/board/work.sh` | one table of who is on what, how far along and who is stuck, joined at call time from board, git, Orca and the run ledger; read-only |
| `check-edit` | `[V]` | `lib/gate/check-edit.sh` | check-edit signal for execute: did the build weaken the checks the spec names, from a base ref diff |
| `classify floor` | `[V]` | `lib/classify/lane-classify.sh` | the diff floor: full when changed paths hit a hard path, else the size floor for the chosen lane |
| `classify risk` | `[V]` | `lib/classify/lane-classify.sh` | risk verdict for a task and its files: full when the lane is full or a full-lane flag fires |
| `flick` | `[V]` | `lib/decide/flick.sh` | pick one of N through a decision API; shadow-only, fails open, always exit 0 |
| `lane data` | `[V]` | `lib/gate/lane-data.sh` | the one reader of lane data ([lane.<name>] and [lanes] in kit.toml) for the gate ledger and the classifier |
| `orchestrate --backend orca` | `[V]` | `lib/queue/orca-backend.sh` | opt-in Orca backend for the mega runner: sub-goals as Orca Tasks with supervised workers, state read live |
| `push-refs` | `[V]` | `lib/gate/push-refs.sh` | names where each push in a shell command lands, and refuses any push it cannot prove stays off a default branch, used by the ship-gate |
| `recheck-sample decide` | `[V]` | `lib/gate/recheck-sample.sh` | decide and record whether an execute run rechecks its end-verifier PASSes, keyed on the rid |
| `spec-depth` | `[V]` | `lib/spec/spec-depth.sh` | read and check the Depth line of a spec header: level, wants and check verbs |
| `stats ceremony` | `[V]` | `lib/stats/src/stats/ceremony.py` | ceremony lens: gate work and subagent dispatches versus progress and catches, per gate, from the run ledger |

