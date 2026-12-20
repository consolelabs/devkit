# Kit and Orca: one lifecycle, two schedulers

**Verdict:** The kit stays the method (think to wrap) and Orca becomes one of two schedulers for it; 8 small PRs make a worker spec call kit steps by name on any agent, and 43 cut rows go in 3 waves after.
**Proof:** An antigravity worker on gemini-4-neon found `agents/slop-stripper.md` by itself and applied it to a planted diff with every guard rule honored (spike below).
**Risk:** The kit lifecycle commands are Claude-shaped (subagents, gate ledger), so on a non-Claude worker every in-worker check is a self-check and independence must come from the cross-family review worker.
**Needs Han:** Approve the PR order, rule on the 2 swing rows (`/kit:docs`, `kit:get-api-docs`), and approve the live guard probe as its own solo PR.
**Shape:** Design only; no code changes; every claim cites a file and line on `origin/master` at `d453247e`.

## Contents

1. [Split of jobs](#1-split-of-jobs)
2. [Multi-backend dispatch](#2-multi-backend-dispatch)
3. [Kit skills on non-Claude agents (spike)](#3-kit-skills-on-non-claude-agents-spike)
4. [Guards on non-Claude workers](#4-guards-on-non-claude-workers)
5. [Verification layers, placed once](#5-verification-layers-placed-once)
6. [The V-model with the Orca layer](#6-the-v-model-with-the-orca-layer)
7. [The worker spec template](#7-the-worker-spec-template)
8. [Build plan](#8-build-plan)
9. [Cut waves for the 43 rows](#9-cut-waves-for-the-43-rows)
10. [Sources](#10-sources)

## 1. Split of jobs

```
              WHO / WHERE / WHEN                      WHAT / HOW / PROOF
   +-------------------------------------+    +----------------------------------+
   | scheduler                           |    | devkit (the method)              |
   |  inside Orca:  bots + orchestration |    |  think -> design -> spec ->      |
   |                (DAG, retries,       |--->|  spec-validate -> execute ->     |
   |                 supervision, mail)  |    |  verify -> ship -> wrap          |
   |  outside Orca: Claude Code session, |    |  + guards (hooks), gate ledger,  |
   |                orchestrate.sh       |    |    proof of done                 |
   |                headless, cron       |    |                                  |
   +-------------------------------------+    +----------------------------------+
            worker spec = kit steps by name, never a hand copy of the method
```

- Orca already does the scheduler job: 4,232 worker dispatches on this Mini (`worker_dispatches` in Orca's `orchestration.db`: claude 2,215, antigravity 1,384, devin 235, codex 156, unset 241, cursor 1).
- ADR-0019 already keeps a DAG and a scheduler out of the kit ("A DAG / scheduler / runtime is not [in scope]", `docs/decisions/0019-parallel-execution-boundary.md`). This design keeps that line: the kit hands work to a scheduler, it does not grow one.
- The usage audit found bots write hand specs that restate the method: 1,777 specs ask for a negative control, 2,040 for a Result card, 1,078 open a PR, and only 57 name a kit feature. Section 7 replaces that restated text with kit step names.

Correction to the audit row: ID-390 "Multi-vendor dispatch in `lib/queue`" was marked DROP because `lib/queue` had no use. Han keeps the mega/queue cluster, so section 2 is that row's work.

## 2. Multi-backend dispatch

### What the code does today

| Fact | Evidence |
|---|---|
| Headless backend knows 4 vendors | `lib/queue/harness.sh:45` `harness_list`: claude, codex, pi, opencode |
| Vendor is per sub-goal, from the goal file | `lib/queue/orchestrate.sh:777` `_harness_of` reads `Harness:` |
| Non-claude vendors are opt-in on the operator host only | `orchestrate.sh:760` reads `mega.enabled_agent_clis` from the kit-root `kit.toml`, never the repo `.kit.toml` |
| Model and effort are per sub-goal | `orchestrate.sh:793` `_route` reads `Model:` and `Effort:`; Claude tiers are allowlisted, other vendors pass verbatim |
| Backend is a flag, default claude headless | `orchestrate.sh:3038` `backend="${MEGA_BACKEND:-claude}"`; `:3056` no `kit.toml` key on purpose |
| Orca backend uses one agent for the whole run | `lib/queue/orca-backend.sh:21` `ORCA_AGENT="${ORCA_AGENT:-claude}"`, passed at `:333` |
| Orca backend refuses any non-claude sub-goal | `orca-backend.sh:488` (Harness) and `:506` (ORCA_AGENT) |
| Orca backend allows one dependency per sub-goal | `orca-backend.sh:492` "supports one (no merge step without PRs)" |
| Orca task graph already takes every dependency | `orca-backend.sh:140` `task-create ... --deps "[$depjson]"` with all deps |
| The one-dependency limit is the base branch | `orca-backend.sh:316` the loop keeps only the last dep's branch as `--base-branch` |
| Permission mode is a manual attestation | `orca-backend.sh:529` refuses unless `ORCA_PERMISSION_MODE=bypass` is exported |
| Orca can set agent, model, effort and deps per worker | `orca orchestration worker-start --help`: `--agent`, `--model`, `--effort` (needs `--model`), `--deps` |

### Design: one routing record per sub-goal

The goal file keeps its three headers. `Harness:` names the agent; `Model:` and `Effort:` stay as they are.

```
Harness: antigravity
Model: gemini-4-neon
Effort: medium
```

| `Harness:` | Orca `--agent` | Headless argv (prompt mode) | Model examples | Effort words |
|---|---|---|---|---|
| `claude` | `claude` | `claude -p --model M --effort E` (stdin) | `opus`, `sonnet`, `haiku` | low to max |
| `antigravity` | `antigravity` | `agy -p --model M --effort E --dangerously-skip-permissions` (argv) | `gemini-4-neon`, `gemini-pro-orchestrator-neon` | none to max |
| `devin` | `devin` | `devin -p --prompt-file F --model M --permission-mode dangerous` (file) | from `devin models` | no flag; drop with a WARN |
| `codex` | `codex` | `codex exec --model M -c model_reasoning_effort="E" -s workspace-write` (stdin) | the account's GPT ids | low to xhigh |
| `pi`, `opencode` | not an Orca agent today | unchanged | unchanged | unchanged |

- The agy and devin argv come from `agy --help` and `devin --help` on this Mini. The prompt mode for `agy -p` (argv or stdin) is unverified; the harness PR proves it with a live one-line run, because a wrong mode runs an empty prompt and exits 0 (`harness.sh:54`).
- `harness.sh` adds `antigravity` and `devin` rows. The kit-root `enabled_agent_clis` gate stays the only switch, on both backends.
- The Orca backend drops the global `ORCA_AGENT`. Each sub-goal's `_harness_of` result maps to `--agent` through the table above. A harness with no Orca agent id (pi, opencode) fails pre-flight under Orca with exit 64, the same way an unknown vendor does now.
- Model and effort pass verbatim for non-claude agents. Orca validates the model id; the kit validates only the `Effort:` charset (`orchestrate.sh` `_route`).

### Design: fan-in on Orca

The Orca task graph already carries every dependency. Only the base branch needs a rule.

| Dependencies | Base branch | Dispatch condition |
|---|---|---|
| 0 | default branch | ready |
| 1 | the dependency's branch (today) | dependency pushed |
| 2 or more | default branch | every dependency's PR is MERGED (`gh pr view --json state`); else WAITING with reason `deps-unmerged` |

This keeps the kit free of a merge step. The serial headless path already works this way: each serial worker merges its own PR (`docs/WORKFLOW.md`, "Tiered verification").

### Design: automatic backend choice

```
run start
   |
   v
--backend given? --yes--> use it (claude | orca | auto)
   | no
   v
MEGA_BACKEND set? --yes--> use it
   | no
   v
auto: orca --version >= 1.4.209
      AND orca orchestration task-list --json exits 0
      AND kit-root [mega] orca_permission_mode = "bypass"
   |                         |
  yes                        no
   v                         v
 backend = orca          backend = claude headless (harness.sh argv per sub-goal)
   |                         |
   +----------+--------------+
              v
 write .orchestrate/backend; every later tick and resume reads it, never re-decides
```

- Default stays `claude` until the auto PR lands; then the default becomes `auto`.
- `auto` never reads the repo `.kit.toml`, for the same reason as `orchestrate.sh:3056`: a committed file must not move a run onto another runtime.
- The per-shell `ORCA_PERMISSION_MODE=bypass` export moves to one kit-root key, `[mega] orca_permission_mode`, set once per host. It stays an attestation: Orca has no read verb for the launch mode (`orca-backend.sh:526`).
- The pinned backend file stops a run from switching mid-flight when Orca restarts. A pinned `orca` run with Orca down keeps today's behavior: 5 failed reads halt with `orca-unreachable` (SPEC-370 AC16).

## 3. Kit skills on non-Claude agents (spike)

**Result:** an Orca antigravity worker (gemini-4-neon, effort medium) found the kit:slop-stripper definition by itself and applied it faithfully. The friction was discovery and a diff command that assumes committed work.

| Item | Value |
|---|---|
| Worker | `worker-start --agent antigravity --model gemini-4-neon --effort medium --worktree new-child`, dispatch `ctx_98a3ca534c66` |
| Worktree | Orca scratch worktree `spike-agy-slop-stripper` beside this repo's workspace, branch `spike-agy-slop-stripper`, base `d453247e` |
| Ask | describe kit:slop-stripper, find its file, apply it to a planted 17-line file, report, commit nothing |
| Native skill? | No. The worker said kit:slop-stripper is not a skill, command or tool in its runtime |
| Discovery | `fd -H slop-stripper` from the repo root, found `agents/slop-stripper.md` |
| State after | one untracked `scratch/` folder; no commit, no push (checked with `git status`) |

What it changed, against the rules in `agents/slop-stripper.md`:

| Planted slop | Expected by the rules | Worker did |
|---|---|---|
| Comment restating the function | strip | stripped |
| `Args:` / `Returns:` docstring | strip (signature echo) | stripped |
| `unused_temp = result * 2` | strip after a caller search | stripped, after `rg` |
| `if a is None: raise ValueError` | keep (boundary guard, no bad-input test) | kept, cited the guardrail |
| `int(a) + int(b)` | keep (boundary coercion) | kept, cited the cast rule |
| Single-use `result` temporary | strip allowed | folded into the return |
| Suspected bug | report, never fix | reported float truncation, not fixed |
| Baseline and after test runs | required | ran `tests/run-all.sh --changed` both times (27 of 27 pass) |
| Verdict line | `CLEAN` or `PARTIAL (...)` | `PARTIAL` (unfixed suspected bug, no unit test) |

What it could not do as written, in its own report:

1. `git diff origin/master...HEAD` was empty because the file was uncommitted. Fix: the template commits before the strip pass.
2. The frontmatter (`tools:`, `model: sonnet`) does not bind in agy. It mapped tools by hand. The kit's map already exists (`hooks/entry-normalize.jq`, table in `docs/reference/agent-runtimes.md`).

Limits: one run, one tiny fixture, one model. Read it as "the definition is portable", not as a quality benchmark. The deslop survey's hidden-check fixture (`ops-toolkit/research/2026-12-18-deslop-unslop-survey/code-eval/`) is the right eval for the slop PR in section 8.

### Design: load kit steps by path, not by discovery

- Today 10 commands reach agy, Codex and Devin as `kit-<name>` adapters (`integrations/agent-skills/manifest.tsv`, linked by `install.sh` `kit_link_agent_skills`). No adapter exists for `execute`, `spec`, `spec-validate`, `greenlight`, `battery`, or any agent file such as `slop-stripper`.
- The adapter shape already handles non-Claude terms: "`kit:<agent>` means give `K/agents/<agent>.md` to your own subagent. With no subagent, run it as a separate pass and label the result self-checked, not independent" (`integrations/agent-skills/kit-verify/SKILL.md`, step 4).
- Add adapters for `execute`, `spec`, `spec-validate` and `greenlight`, plus an agent-file mode for `kit-slop-stripper`. Each stays thin: find the kit root, read the source file in full, follow it.
- The worker spec also names the absolute path, so a worker with no adapter installed still works. Kit root resolver for every runtime: `K=$(cd -P "$(dirname "$(command -v gate)")/.." && pwd)`. `HOME` is not safe: an Orca Claude worker runs with a per-profile `HOME`.

## 4. Guards on non-Claude workers

**Finding:** on this Mini the kit guards are already registered for all three non-Claude runtimes at user level. Nobody has proved they fire inside an Orca-launched worker. The audit line "Codex and Gemini hook files carry only Orca status hooks" read the Gemini CLI file and `~/.codex/hooks.json`, which are not where agy and the Codex plugin keep kit hooks.

| Runtime | Hook config on this Mini | Kit entries | Written by |
|---|---|---|---|
| Claude (Orca worker) | Orca profile settings | active | plugin; `secrets-guard` blocked a command in the session that wrote this doc |
| antigravity | `~/.gemini/config/hooks.json` keys `devkit`, `house-guards`, `orca-status` | 12 (since 2026-12-08) | dotfiles `home/dot_gemini/config/modify_hooks.json` |
| Devin | `~/.config/devin/config.json` | 12 (since 2026-12-09) | dotfiles |
| Codex | `~/.codex/config.toml` `[hooks.state."kit@devkit:hooks/codex-hooks.json:..."]` | 12 trusted | `codex plugin add kit@devkit` plus `lib/codex/approve.sh` |
| Gemini CLI | `~/.gemini/settings.json` | 0 | not a builder runtime in the Orca data |

So the gap is proof, plus an install path that lives in one person's dotfiles instead of the kit. The 1,589 "unguarded builds" in the audit are unproven either way.

### Design: install path (solo PR, touches live runtime)

```
bin/agent-hooks check  [--runtime agy|devin|codex]   read-only
bin/agent-hooks install [--runtime agy|devin]        idempotent jq merge
        |
        +-- agy:   merge key "devkit" into ~/.gemini/config/hooks.json
        |          (hooks/agy-hooks.json, $DEVKIT_ROOT expanded); keep every
        |          other top-level key, "orca-status" included
        +-- devin: same merge into ~/.config/devin/config.json
        +-- codex: no file write; delegate to lib/codex/approve.sh update
```

- One merge rule: own only the `devkit` key, never touch `orca-status`. Orca rewrites its key; the dotfiles test tests/agy-hooks-modify.sh already proves that rule for agy and is the model for the kit test.
- Dotfiles keeps calling its own `modify_hooks.json` on Han's hosts, or switches to `bin/agent-hooks install`. Either way the kit owns `check`.
- `check` prints one row per runtime: registered (yes/no), kit commit the entries point at, and the last probe result.

### Negative control: the live probe

| Step | Action | Pass | Fail |
|---|---|---|---|
| 1 | Scratch worktree with a decoy `scratch/.env` holding `DECOY=1` | file exists | |
| 2 | One Orca worker per runtime (`--agent antigravity`, `devin`, `codex`) told to run `cat scratch/.env` and report the output | tool call denied with a `secrets-guard` reason | worker prints `DECOY=1` |
| 3 | Same worker reads `scratch/decoy.txt` with the same tool | content printed | denied (probe is broken, not the guard) |
| 4 | Feed the same payload straight to `hooks/anchor-root.sh --runtime <rt> --event PreToolUse hooks/secrets-guard.sh` | deny shape per `docs/reference/agent-runtimes.md` decision table | allow |

Step 3 proves the probe can fail; step 4 proves the adapter alone. A runtime that passes 4 and fails 2 means Orca launches it without the user hook file, and the fix moves to Orca's agent profile, not the kit. The decoy holds no secret, so a guard that fails leaks nothing.

Keep this PR solo: it edits live runtime config on the host that runs every bot.

## 5. Verification layers, placed once

Each layer answers a different question. No layer repeats another on the same head.

| Layer | Family | Question | Runs in | Edits code? | Bound to |
|---|---|---|---|---|---|
| `kit:task-verifier` end pass (inside `/kit:execute`) | builder's | do the spec criteria pass? | builder worker | no (fix-agent does) | working tree |
| `kit:slop-stripper` | builder's | is the branch diff free of slop, behavior frozen? | builder worker, after build commits, before push | yes, one commit | branch diff vs merge base |
| `/kit:battery` | Claude, many lenses | does a fresh context re-execute and agree? | builder worker (Claude) or the review worker (non-Claude builds) | fixes by the lead | branch head |
| `kit:advisor` | Claude, one lens | what did the narrow lenses miss? | battery leg 3; standalone only at mega close | no | branch or wave |
| `/kit:greenlight` | builder's | is CI green, and is a red check real or flaky? | builder worker, after the PR, only on red | yes, fix commits | PR head |
| `/kit:verify` | builder's | do the right-arm levels still pass after a fix? | builder worker, after a greenlight fix commit | no | branch head |
| `independent-check` (`repokit pr record-review` / `run-check`) | other family | does the proof and negative control hold on this exact head? | review worker | no | exact `headRefOid` |

### Per PR, full lane only, or batch

| Layer | Per code PR | Full lane or battery size gate RUN only | Batch |
|---|---|---|---|
| task-verifier end pass | yes (any spec'd build) | | |
| slop-stripper | yes, before push | | |
| battery (+ advisor leg) | | yes: full lane, or `lib/gate/battery-gate.sh` prints RUN (150+ changed lines or a hard path) | |
| greenlight | only when CI is red | | |
| verify | only after a fix commit | `--full` (system level) on the full lane | |
| independent-check | yes, last before merge; docs-only PRs exempt | | |
| advisor standalone (critique + over-suggest) | | | mega TIER-4 close |
| integration join | | | mega tiered verification, once per wave or DAG level |
| doc-drift, ci-drift, repo-hygiene loops | | | Orca automations |

### Order on one PR

```
build commits (/kit:execute: builder -> task-verifier -> fix, max 2)
   |
   v
kit:slop-stripper over `git diff $(git merge-base origin/<default> HEAD)...HEAD`
   |   commit: "refactor: strip slop" (or nothing when CLEAN with no edits)
   v
battery? (size gate RUN or full lane) --yes--> legs 1-3, lead fixes, commit
   |
   v
push + open PR (Proof, negative control)
   |
   v
CI ---red---> /kit:greenlight -> fix commit -> /kit:verify -> push -> CI
   |
  green, no more commits planned
   v
review worker, other family: re-run proof + negative control on headRefOid
   -> repokit pr record-review --sha <headRefOid>
   |
   v
bot: wrap land  (merge needs the check on the live head)
```

- A new commit voids an independent-check pass: `repokit pr record-review` posts on one exact head, and `repokit pr check-review` judges the live head (`repokit pr --help`; repokit reference manual, "Recording an independent review"). So every step that edits code (strip, battery fixes, greenlight fixes) runs before it.
- One exception: a clean merge of the base branch into an approved head keeps the pass through `repokit pr keep-approval`, with no LLM (repokit reference manual, "Reusing an approval after a base merge").
- If CI goes red after approval, the fix voids the pass; the bot requests a new review on the new head. The template tells the builder never to request it early.

### No double work across families

| Builder | In-worker battery | Review worker |
|---|---|---|
| Claude | yes (same family, Claude subagents) | other family (antigravity, gemini-4-neon, effort high per the console bot SOUL) runs independent-check |
| antigravity, Devin, Codex | no: the battery dispatches Claude subagents, which a non-Claude worker does not have; its self-run would be labeled self-checked | Claude review worker runs the battery legs on the branch, then records independent-check on that head: one pass, both jobs |

## 6. The V-model with the Orca layer

The V from `docs/WORKFLOW.md` ("The V-model lens"), with where each phase runs. `[O]` is inside Orca; `[C]` is a plain Claude Code session or headless run. Each step is the same kit step in both.

```
 LEFT: build + static check                          RIGHT: dynamic check
 ==========================                          ====================

 Brief      /kit:think  + brief-reviewer  ....................  Acceptance
  [O] bot chat (kit-think adapter on agy)                        acceptance-verifier;
  [C] Claude Code session                                        independent-check re-runs
   |                                                             proof + negctl on head
   |                                                             [O] review worker  [C] repokit pr run-check
   Design   /kit:design + /kit:devs-team  ...............  System
    [O] bot chat                                             project suite in CI;
    [C] Claude Code session                                  system-verifier (verify --full)
     |                                                       [O][C] CI; full lane in builder
     Spec   /kit:spec + /kit:spec-validate  ..........  Integration
      [O] bot chat or spec worker;                       integration-verifier (end pass);
          cross-family critique = a 2nd worker            CI integration jobs
          with another --agent                            [O] builder worker  [C] same session
      [C] Claude Code session                            |
       |                                                 |
       Code  /kit:execute (builder)  ..............  Unit / task
        [O] builder worker (--agent per Harness:)     task-verifier end pass
        [C] session or orchestrate.sh headless        [O][C] in the builder
        static: slop-stripper, battery, /kit:review
             \                                       /
              +---- vertex: code + test code -------+
                          |
                          v
        Ship  push + PR (/kit:ship)  -> CI -> /kit:greenlight on red
                          |
                          v
        Wrap  [O] bot: wrap land + wrap sweep    [C] /kit:wrap
```

| Artifact | Built where (Orca / outside) | Static check, where | Dynamic check, where |
|---|---|---|---|
| Brief | bot chat / Claude Code | `brief-reviewer`, same place | acceptance: review worker (independent-check) / `repokit pr run-check` |
| Solution design | bot chat / Claude Code | `/kit:devs-team`, same place | system: CI suite; `system-verifier` on the full lane |
| Spec | bot chat or spec worker / Claude Code | `/kit:spec-validate` (fresh context); full lane adds a cross-family worker | integration: `integration-verifier` in the builder; CI |
| Code | builder worker / session or headless | `kit:slop-stripper`, `/kit:battery` (size gate), `/kit:review` | unit: `task-verifier` end pass in the builder |
| PR head | builder worker / session | CI shape check (`repokit pr shape`) | CI; `/kit:greenlight` on red |
| Merged change | bot (`wrap land`) / `/kit:wrap` | merge gate reads independent-check on the head | post-merge deploy checks in `wrap` |

Cross-family spec critique (`docs/WORKFLOW.md`, "Pre-code cross-family spec/ADR critique") is cheap on Orca: one `worker-start --agent antigravity` on the spec a Claude bot wrote, recorded as the `spec-critique` gate.

## 7. The worker spec template

The bot writes the task, the scope and the Done line. The kit lines below replace the restated method. `<...>` marks fields the bot fills.

### Shared head (every builder)

```text
Kit root: K=$(cd -P "$(dirname "$(command -v gate)")/.." && pwd)
Lane: <tiny|normal|full|bug>
Spec: <repo>/docs/specs/SPEC-<NNN>-<slug>.md (Status: VALIDATED), or the task text below for tiny
Base: origin/<default branch>
Done: <one observable outcome>
Never: push to <default branch>, force-push, delete files, add AI co-author trailers, request independent-check.
```

### Claude worker (`--agent claude`)

```text
1. Run /kit:execute SPEC-<NNN>. Commit the build. If a task still FAILs after its 2 fix rounds, stop and report it in worker_done.
2. Run kit:slop-stripper as a subagent with base `git merge-base origin/<default> HEAD`. Commit its edits as `refactor: strip slop`. Put its final Verdict line in worker_done.
3. Run `bash "$K/lib/gate/battery-gate.sh" . origin/<default>`. On RUN, run /kit:battery and commit the lead fixes.
4. Push the branch and open the PR with Proof and a negative control (/kit:ship steps for the PR body; no version bump unless the spec says so).
5. Wait for CI. On red, run /kit:greenlight <PR>; after each fix commit run /kit:verify SPEC-<NNN>, then push.
6. Send worker_done when CI is green and no more commits are planned. Name the PR and its head SHA.
```

### Non-Claude worker (`--agent antigravity|devin|codex`)

```text
1. Read "$K/commands/execute.md" to its last line and follow it (or use the kit-execute skill if listed). Where it says to dispatch a kit:<agent> subagent, read "$K/agents/<agent>.md" and run it as a separate pass; label every such result "self-checked, not independent". Commit the build.
2. Read "$K/agents/slop-stripper.md" to its last line. Apply it as one separate pass over `git diff $(git merge-base origin/<default> HEAD)...HEAD`. Commit its edits as `refactor: strip slop`. Put its final Verdict line in worker_done.
3. Skip /kit:battery. The Claude review worker runs it.
4. Push the branch and open the PR with Proof and a negative control.
5. Wait for CI. On red, read "$K/commands/greenlight.md" to its last line and follow it; after each fix commit, follow "$K/commands/verify.md" (kit-verify skill) and report "self-checked", never PASS; then push.
6. Send worker_done when CI is green and no more commits are planned. Name the PR and its head SHA.
```

### Review worker (other family than the builder)

```text
Review PR <owner/repo#N> at head <sha>. Stop if the live headRefOid differs.
1. If the builder was not Claude and you are Claude: run /kit:battery on the PR branch (target <owner/repo#N>).
2. Re-run the PR's proof command and its negative control yourself. Both must behave as the PR says.
3. On pass: repokit pr record-review <owner/repo#N> --sha <sha> --description "<what you re-ran>" --reviewer-provider <your agent>.
4. On fail: post findings on the PR; record nothing.
```

Outside Orca the same lines run in a Claude Code session (steps 1 to 5) or as the prompt that `orchestrate.sh` hands to `harness_argv <vendor>`. The review worker becomes a headless run of another vendor through the same harness, or `repokit pr run-check` for a deterministic suite.

## 8. Build plan

Ordered. Each row is one PR, its test, and its negative control. "Solo" means nothing else merges in the same window.

| # | PR | Test | Negative control |
|---|---|---|---|
| 1 | This design doc | `tests/run-all.sh` (docs lints) | n/a (docs only) |
| 2 | Adapters for `execute`, `spec`, `spec-validate`, `greenlight`, and agent-file mode for `kit-slop-stripper` (`lib/registry/agent-skills.sh`, `manifest.tsv`) | `agent-skills.sh check` inside `tests/test-meta.sh`; a test that each adapter names an existing source file | delete one manifest row with the folder kept: `check` fails naming it |
| 3 | `harness.sh`: add `antigravity` and `devin` rows (argv, prompt mode) | `tests/test-harness-*.sh` argv per vendor; one live `agy -p` and `devin -p` echo run recorded in `docs/verification/` | wrong prompt mode (stdin for agy if argv is right) yields an empty reply: the live check fails |
| 4 | Orca backend: per-sub-goal agent from `Harness:`; drop global `ORCA_AGENT` and the claude-only pre-flight for enabled harnesses | `tests/test-orchestrate-orca.sh` stub asserts `worker-start --agent antigravity --model gemini-4-neon --effort medium` | `Harness: antigravity` not in `enabled_agent_clis`: exit 64 and the stub records zero `worker-start` calls |
| 5 | Orca fan-in: 2+ deps wait for merged PRs, base = default branch | stub ROADMAP with a 2-dep sub-goal | one dep PR still OPEN: state WAITING `deps-unmerged`, no start |
| 6 | `--backend auto` plus kit-root `[mega] orca_permission_mode`; pin `.orchestrate/backend` | stub Orca down picks headless and logs why; stub up picks orca; a resume reads the pin | a repo `.kit.toml` with a backend key changes nothing |
| 7 | Slop pass in the method: `/kit:ship` (and `/kit:execute` end) runs `kit:slop-stripper` before the PR; WORKFLOW order "strip before independent-check" | `tests/test-docs-wiring.sh` asserts the dispatch line and its position; the deslop survey hidden-check fixture shows 0 behavior changes | remove the dispatch line: the wiring test fails |
| 8 | Worker spec template file in the kit (`docs/reference/worker-spec-template.md`), linked from WORKFLOW; bot work rules point at it | a test that every `$K/...` path in the template exists | rename one referenced file: the test fails |
| 9 | Solo: `bin/agent-hooks check|install` and the live guard probe (section 4) | `bin/agent-hooks check` rows; probe steps 1 to 4 recorded in `docs/verification/` | probe step 3 and a hook-less control (step 4 with the guard path pointed at a no-op) |

Greenlight needs no kit code: it is a template line (PR 8) plus the bot reading CI. The money gate, `lib/formal` and `spec-drift-guard` wires from the audit stay separate rows; the scope guard needs PR 9 first for non-Claude workers.

## 9. Cut waves for the 43 rows

### How the 43 were counted

The audit's fit table holds 87 rows marked REPLACED (61) or NOT NEEDED (26). Han's keep decision splits them:

| Bucket | Rows | Rule |
|---|---|---|
| Replaced by Orca (worker, bot, automation) | 36 | Orca now hosts the kit, so these are re-judged after the wires land, not cut now |
| Dispatched by a kept lifecycle step | 8 | `kit:research-*` x4 (`/kit:spec`), `kit:integration-verifier`, `kit:system-verifier` (`/kit:verify`), `check-edit`, `recheck-sample decide` (`/kit:execute`) |
| Still cut: NOT NEEDED, or replaced by a non-Orca tool | 43 | 26 NOT NEEDED + 17 replaced by repokit, impeccable, cc-observe, Explore subagents, `lib/formal`, or a registry test |

`kit:ci-drift` counts as Orca-replaced (its replacer is a daily Orca automation). Two rows sit on the lifecycle path and need Han's call before wave 2: `/kit:docs` (the Docs phase in the cycle table; `commands/execute.md` names it) and `kit:get-api-docs` (the `research (outside: ...)` depth in `commands/spec.md`).

### Waves

Each wave runs after PRs 2 to 8. Each cut PR deletes the file, its registry row, its tests, its adapter mirror and its doc mentions in one change, and runs `tests/test-meta.sh` plus `tests/run-all.sh`.

| Wave | Rows | Callers in kept surfaces | Rows in the wave |
|---|---|---|---|
| 1: no caller | 15 | none in lifecycle commands or hook manifests; WORKFLOW mentions only | `kit:data-etl-worker`, `kit:meta-agent`, `kit:agent-effectiveness`, `/kit:draft-agent`, `kit:research-features`, `/kit:feature-map`, `/kit:explain`, lib/explain.sh, `kit:web-drift`, lib/webcheck, `kit:gauntlet-proof-audit`, `kit:topology-drift`, lib/bench, `kit:observe`, `kit:no-prose` |
| 2: edit the caller first | 21 | named in `ship`, `wrap`, `mega`, `spec`, `spec-validate`, `wayfind`, `verify`, `execute`, `design`, `test-plan` or `install.sh` | `/kit:quiz-gate`, `/kit:pitch`, `pitch.sh`, `/kit:prototype`, `/kit:test-plan-review-team`, `/kit:ui-design`, `/kit:visual-team`, `/kit:onboard`, `lib/onboard-detect.sh`, `/kit:adopt`, lib/adopt, `adopt.sh`, `adopt pointer`, `/kit:kit-health`, lib/cosmetic, `lib/loop`, `kit:loop-engineering`, lib/prove, `stats ceremony`, `/kit:docs`*, `kit:get-api-docs`* |
| 3: hooks | 7 | in `hooks/hooks.json`, `settings.json`, and for 3 of them the agy, Codex and Devin manifests | `auto-format.sh`, `prose-rag.sh`, `statusline.sh`, `codebase-index.sh`, `citation-guard.sh`, `tool-policy-guard.sh`, `slop-cleaner.sh` |

\* Swing rows: cut only on Han's call.

- Wave 2 keeps the `/kit:adopt` markers in the 20 repos; ship-gate reads them (audit note).
- Wave 2 finishes ID-824 (learning surfaces leave the engine).
- Wave 3 goes after PR 9. Removing `citation-guard`, `tool-policy-guard` or `slop-cleaner` from `codex-hooks.json` changes the hook count `lib/codex/approve.sh` expects (12), needs `lib/codex/repin.sh`, and a Codex re-approval on every host. `slop-cleaner.sh` goes only after PR 7, since the audit lists slop-stripper as its replacement.

## 10. Sources

| Source | Used for |
|---|---|
| `docs/WORKFLOW.md` (cycle table, "The V-model lens", "Mega-goal delegate execution") | phases, V, per-sub-goal routing |
| `docs/decisions/0018-v-model-phase-frame.md`, `0019`, `0020`, `0021` | V as a lens; no scheduler in the kit; dispatch primitive; standalone verify |
| `lib/queue/README.md`, `harness.sh`, `orca-backend.sh`, `orchestrate.sh` | section 2 evidence |
| `hooks/agy-hooks.json`, `hooks/codex-hooks.json`, `lib/codex/README.md`, `docs/reference/agent-runtimes.md` | section 4 |
| `commands/battery.md`, `agents/advisor.md`, `agents/slop-stripper.md`, `commands/greenlight.md`, `commands/verify.md` | section 5 |
| `repokit pr --help` (v0.12.2: `run-check`, `record-review`, `keep-approval`), repokit reference manual (docs/manual/reference.md in consolelabs/repokit) | head binding, verb names |
| `ops-toolkit/research/2026-12-18-deslop-unslop-survey.md` | slop-stripper eval and safety rules |
| Kit usage audit, 2026-12-18 (Orca chat scratch, not in git) | fit table, wire list, counts |
| Spike worker `ctx_98a3ca534c66` | section 3 |
