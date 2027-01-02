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
| `/kit:absorb` | `[H/I]` | Maintainer-only: audit the kit's upstream sources |
| `/kit:assign` | `[H/I]` | Turn backlog item ID-NNN into a goal draft |
| `/kit:battery` | `[H]` | Alias for /kit:final-review |
| `/kit:debug` | `[H/I]` | Root-cause debugging, before any fix. Use for any bug, regression, test failure: 'fix this bug', 'why does X fail', 'it broke', 'debug X', … |
| `/kit:design` | `[H/I]` | Shape HOW to build, after /kit:think and before /kit:spec: 'design the solution', 'how should we build X', 'compare approaches', 'architect… |
| `/kit:devs-team` | `[H/I]` | Multi-lens critique of a solution design |
| `/kit:dispatch` | `[H/I]` | Run several disjoint specs in parallel |
| `/kit:docs` | `[H/I]` | Update project docs to match the code |
| `/kit:execute` | `[H/I]` | Build the whole spec and verify it |
| `/kit:final-review` | `[H/I]` | Final independent review of a finished branch |
| `/kit:gauntlet` | `[H/I]` | Probe and revise docs until a cold agent succeeds |
| `/kit:greenlight` | `[H/I]` | Get an open PR's CI green |
| `/kit:grill` | `[H/I]` | Interview me until the task is clear |
| `/kit:mega` | `[H/I]` | Split a big goal into a sub-goal roadmap |
| `/kit:next` | `[H/I]` | Do the next undone spec task |
| `/kit:retro` | `[H/I]` | Retrospective after shipping |
| `/kit:review-team` | `[H/I]` | Parallel multi-reviewer code review |
| `/kit:review` | `[H/I]` | Paranoid code review of changes |
| `/kit:ship` | `[H/I]` | Ship: tests, changelog, commit, PR |
| `/kit:spec-critique` | `[H/I]` | Adversarial review of a spec |
| `/kit:spec-validate` | `[H]` | Alias for /kit:spec-critique |
| `/kit:spec` | `[H/I]` | Write a spec for a feature |
| `/kit:start` | `[H/I]` | What's next: detect state, suggest a command |
| `/kit:test-plan` | `[H/I]` | Test-case matrix from a spec |
| `/kit:test-write` | `[H/I]` | Write tests from a spec's test plan |
| `/kit:think` | `[H/I]` | Challenge a new idea before any spec: 'should we build X', 'is X worth it', 'think about X', 'brainstorm X', 'design X' (/kit:design follow… |
| `/kit:verify` | `[H/I]` | Re-run verification, no rebuild |
| `/kit:wayfind` | `[H]` | Map work too big for one session |
| `/kit:wrap` | `[H/I]` | Close out a session: 'wrap up', 'land it', 'tổng kết session', 'wrap lại đi', 'distill this session' |

## Agents

| Agent | Trigger | Dispatched by | Description |
|---|---|---|---|
| `acceptance-verifier` | `[D]` | execute, final-review, verify | Run the spec's acceptance criteria |
| `advisor` | `[D]` | final-review, mega, review-team +more | Extra generic review lens: critique, extra ideas |
| `api-reviewer` | `[D]` | final-review, review-team | Review a diff: API contract |
| `audit-scanner` | `[D]` | backlog-audit (skill), ci-drift (skill), doc-audit (skill) +more | Evidence scanner for audit loops |
| `break-it` | `[D]` | final-review | Find behavior changes tests miss |
| `brief-reviewer` | `[D]` | think | Review a design brief or requirement |
| `claim-verifier` | `[D]` | - | Try to refute a claim before trusting it |
| `code-reviewer` | `[D]` | devs-team, final-review, review-team | Review code: one lens (security/architecture/tests) |
| `data-etl-worker` | `[D]` | - | Build a data pipeline or transform task |
| `db-migration-worker` | `[D]` | execute | Build a schema migration task |
| `devops-triage` | `[D]` | - | Root-cause a production error alert |
| `doc-verifier` | `[D]` | docs, execute, test-plan | Check docs match the code |
| `fix-agent` | `[D]` | debug, dispatch, execute +more | Fix verifier findings, nothing more |
| `frontend-reviewer` | `[D]` | final-review, review-team | Review a diff: frontend and a11y |
| `infra-reviewer` | `[D]` | final-review, review-team | Review a diff: deploy and infra |
| `integration-verifier` | `[D]` | execute, verify | Check built tasks wire together |
| `performance-reviewer` | `[D]` | final-review, review-team | Review a diff: performance |
| `recheck-verifier` | `[D]` | execute | Re-run a verifier's PASS |
| `research-architecture` | `[D]` | spec | Map a codebase's architecture and conventions |
| `research-context` | `[D]` | spec, test-plan | Brief orientation on one code area |
| `research-pitfalls` | `[D]` | spec | Find risks in a code area before work |
| `research-stack` | `[D]` | spec | Map a codebase's tech stack |
| `responding-to-review` | `[D]` | greenlight, review-team | Assess received review feedback |
| `security-reviewer` | `[D]` | final-review, review-team | Deep security review of a change |
| `slop-stripper` | `[D]` | execute, review-team, ship | Strip AI slop from a branch, same behavior |
| `system-verifier` | `[D]` | verify | Run the whole project test suite |
| `task-verifier` | `[D]` | debug, dispatch, docs +more | Verify a task against its spec criteria |
| `test-writer` | `[D]` | test-write | Write tests from a test-plan matrix |
| `ui-acceptance-verifier` | `[D]` | final-review | Check a PR preview against acceptance criteria |

## Skills

| Skill | Trigger | Description |
|---|---|---|
| `backlog-audit` | `[I]` | Audit the backlog against reality: 'is the board still true', 'dọn backlog' |
| `backlog-reconcile` | `[H]` | Alias for kit:backlog-audit. |
| `blast-radius` | `[I]` | Before changing shared code or wide renames |
| `ci-drift` | `[I]` | Audit all CI: workflows, runners, secrets: 'are the runners clean', 'check the release pipeline' |
| `doc-audit` | `[I]` | Audit all docs against the code: 'are the docs still true' |
| `doc-drift` | `[H]` | Alias for kit:doc-audit. |
| `hunt` | `[I]` | Use only when the user explicitly asks to hunt for big wins ("hunt 10x in this repo"). Costly, never start one on your own |
| `memory-tidy` | `[I]` | Clean up .claude/memory: 'dọn memory' |
| `repo-audit` | `[I]` | Find rot across the repo: 'is anything mis-shelved', 'dọn repo' |
| `repo-hygiene` | `[H]` | Alias for kit:repo-audit. |
| `skill-review` | `[I]` | Review and promote staged skill drafts |
| `stats` | `[I]` | Query or render ledger state and propose backlog rows off anomalies -- "show me the ledger state", "my waived gates", "telemetry", "token c… |
| `system-design` | `[I]` | Own docs/SYSTEM-DESIGN.md and its UML drawings: 'render the UML', 'update the architecture doc', 'HLD' |

## Hooks

| Hook | Trigger | Event | Description |
|---|---|---|---|
| `anchor-root.sh` | `[E]` | - | cd to the repo (or worktree) root, then run the given hook command, unless the hook's module is off. |
| `anti-rationalization.sh` | `[E]` | Stop | Stop hook that blocks Claude from declaring work done while rationalizing incomplete work or guess-fixes. |
| `backlog-stage.sh` | `[E]` | SessionEnd+SessionStart | SessionEnd hook that stages work-items from the session into a staging file, never onto the board. |
| `batch-debt-warn.sh` | `[E]` | PreToolUse | Advisory PreToolUse hook that warns when a session merges a second PR with no lane START in the gate ledger. |
| `board-row-gate.sh` | `[E]` | PreToolUse | PreToolUse hook that blocks a git commit adding a new board row unless the message carries a board-row-ok line. |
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
| `safety-gate.sh` | `[E]` | PreToolUse | PreToolUse hook that blocks destructive deletes, direct pushes to main or master, and force-pushes. |
| `secrets-guard.sh` | `[E]` | PreToolUse | PreToolUse hook that blocks the agent from reading secret files, with the path canonicalized first. |
| `ship-gate.sh` | `[E]` | PreToolUse | PreToolUse hook that refuses a push onto a default branch or one it cannot read, and a PR merge with no proof of done or with a required ga… |
| `spec-drift-guard.sh` | `[E]` | PreToolUse | PreToolUse hook that warns, never blocks, when a newly written file is not referenced by the active spec. |

## Verbs

| Verb | Trigger | Source | Description |
|---|---|---|---|
| `board state-check` | `[V]` | `lib/board/state_check.py` | validate the stored state values of a repo's own registry file; block new drift at commit, report existing drift |
| `board work` | `[V]` | `lib/board/work.sh` | one table of who is on what, how far along and who is stuck, joined at call time from board, git, Orca and the run ledger; read-only |
| `check-edit` | `[V]` | `lib/gate/check-edit.sh` | check-edit signal for execute: did the build weaken the checks the spec names, from a base ref diff |
| `classify floor` | `[V]` | `lib/classify/lane-classify.sh` | the diff floor: full when changed paths hit a hard path, else the size floor for the chosen lane |
| `classify risk` | `[V]` | `lib/classify/lane-classify.sh` | risk verdict for a task and its files: full when the lane is full or a full-lane flag fires |
| `flick` | `[V]` | `lib/decide/flick.sh` | pick one of N through a decision API; shadow-only, fails open, always exit 0 |
| `lane data` | `[V]` | `lib/gate/lane-data.sh` | the one reader of lane data ([lane.<name>] and [lanes] in kit.toml) for the gate ledger and the classifier |
| `merge-refs` | `[V]` | `lib/gate/merge-refs.sh` | finds every PR merge in the text of a shell call and names its PR number, or says it cannot, used by the ship-gate |
| `orchestrate --backend orca` | `[V]` | `lib/queue/orca-backend.sh` | opt-in Orca backend for the mega runner: sub-goals as Orca Tasks with supervised workers, state read live |
| `preview` | `[V]` | `lib/preview/preview.sh` | builds the pages of one pushed branch and prints a link served from this computer |
| `push-guard` | `[V]` | `lib/gate/push-guard.sh` | may git's own pre-push hook decide on this command instead of the ship-gate |
| `push-refs` | `[V]` | `lib/gate/push-refs.sh` | fail-closed parser that names which refs a shell command pushes, used by the ship-gate |
| `recheck-sample decide` | `[V]` | `lib/gate/recheck-sample.sh` | decide and record whether an execute run rechecks its end-verifier PASSes, keyed on the rid |
| `spec-depth` | `[V]` | `lib/spec/spec-depth.sh` | read and check the Depth line of a spec header: level, wants and check verbs |

