# Review standard

Single machine-readable source: [`policy/review-policy.toml`](../../policy/review-policy.toml) (installed at `~/.claude/devkit/policy/review-policy.toml`). Change thresholds, lane rules, blocker kinds, or round caps there, not in prose or command copies.

## Why this standard exists

A measurement from 14 to 20 Dec showed that skipping AI review on small code PRs saved under 1% of tokens and let 2 to 3 real bugs a week through, 4 of 7 in security areas. Mechanical diffs skip AI review. Every code PR gets at least one independent pass from a session that did not build it.

## The easy path

No PR and no review when a change is small and undoable in a minute. Do it in chat yourself: back up, try one, check it, then finish the rest. No worker and no AI review.

If it runs over `easy.max_minutes` (10 min in `policy/review-policy.toml`), stop and say why.

Secrets, money, data loss, root, and core jobs never take the easy path. They get full care.

## Lanes

One goal is one PR, up to `size.builder_target_lines` (2000 lines). Open it as a draft. Small parts are branches that merge into it, not PRs of their own, and it turns ready once: 1 CI run, 1 review. `size.split_over_lines` (2000 lines) is the hard gate: a larger goal is split before review.

Why not smaller: in the week to 26 December, in four repos, PRs of 1200 to 2000 lines took 1.8 hours to merge for each 1000 lines, and PRs of 200 to 600 lines took 3.5. This is a link, not a proof.

| Lane | Matches | AI review | What runs |
|---|---|---|---|
| `mechanical` | `docs`, `format`, `lockfile`, `generated`, `merge-main-only` (approved PR that only merged the default branch) | None | Lead reads the diff and runs `repokit pr run-check <repo#N> --cmd '<cmd>'` (or keeps approval on a clean default-branch merge) |
| `light` | Code at or under `size.light_max_lines` (200 lines) with no `always_full` area | 1 reviewer, not the builder's session, `subagents = false`; on the kit's small path it is one `kit:small-reviewer` with a fresh context | One light pass on exact `headRefOid` with proof and negative control |
| `full` | Code over `size.light_max_lines`, or any `lanes.full.always_full` area (`security`, `money`, `deletion`, `live-system`) | 1 reviewer, not the builder's session | Full first review on exact `headRefOid` with proof and negative control |

Rules across code lanes:

- First check `orca bot work list` before starting a review in Orca.
- Review runs against the exact `headRefOid` with proof and a negative control.
- On approval, record it with `repokit pr record-review <repo#N> --sha <oid> --lane light|full --description '...' --reviewer-provider <provider>`.
- `wrap land` requires a checked PR.

### Small apps

An app the size of Spacedown or Blurred takes the short way: 1 builder, 1 PR, 1 review of the whole, and 1 look at the app in a virtual machine. Say the expected time before the start. A blocker still goes back to the same reviewer, for the fix only. A part that touches security, money or deletion keeps its full review.

## Reviewer models

`[reviewers]` in `policy/review-policy.toml` maps roles to models. Every other file names the role (`gemini`, `claude_light`, `claude_full`), never a model ID. `claude_full` reviews Claude builds, `claude_light` reviews Gemini builds.

`reviewers.pick_rule` sets how a model is chosen: the cheapest model in the other family whose measured first-review catch rate is within 5 points of the best, over at least 20 reviews. A monthly run re-picks from measured cost and catch rate and changes only the `[reviewers]` table.

`reviewers.never` lists banned models. `gemini-pro-orchestrator-neon` is on it: about 6.7M tokens per review against about 0.8M for `gemini-4-neon`, with no better catch rate.

## Review shape: packed by default

`[review_shape]` in `policy/review-policy.toml` sets how a review runs.

- Default `packed`: `lib/review/pack-review.sh <owner/repo#N>` packs the PR description, cited design and spec docs, diff and full touched files. Two tool-free calls judge the same pack: code correctness, and every MUST or acceptance line. A blocker from either means `REQUEST_CHANGES`.
- Run it from a checkout of the repo (or pass `--repo-dir`) that holds the PR head and its base commit: the diff, the file list and every file text then come from local git, with no contents call per file. Any other directory reads through the GitHub API, in parallel and under a per-call time cap (`PACK_REVIEW_GH_TIMEOUT`).
- Full tool-using review only for the `agentic_for` kinds, or when a packed review answers `NEEDS_CONTEXT`.
- Mutation work belongs to the script (`--mutants`), not the reviewer.
- `--test-cmd` and `--mutants` run PR code on this host. Use them for trusted PRs only.

`review_shape.independence` says who may review a Claude build. Change that one line to switch.

| Value | Who reviews a Claude build | What the merge gate checks |
|---|---|---|
| `session` (now) | a fresh Claude session of the `claude_full` role, whatever the size | builder and reviewer sessions are both recorded and differ, and the reviewer has the model of that role |
| `provider` | the `gemini` role | the reviewer is from another model family |

Both ways: a review by another family always counts, and every other rule of the gate stays. Gemini builds go to `claude_light`, or to `claude_full` for the `always_full` kinds.

With `session`:

- The builder writes `Builder-Session: <id>` in the PR body, next to `Builder-Provider`: a plain line of its own, no bullet, no bold. Each session that built a part gets its own line. A cloud session writes two lines, its cloud id and its local UUID (`CLAUDE_CODE_SESSION_ID`).
- The reviewer does not get the builder's conclusion. `pack-review.sh --role claude_full` prints its session as `reviewer session`; a cloud review has the session link.
- Record it with `repokit pr record-review ... --reviewer-provider claude-opus --reviewer-session <id>`. The gate refuses an equal or a missing id.
- A change to a key, a sign-in, money that moves, or the deletion of live data gets one more read by `gemini`, on the final head after the first approval. This read is a rule for people and agents; the gate does not check it.
- The ids are declared under one login. They stop a mistake, not a deliberate lie.

With `provider`, a Claude build of dev, tooling or tests, 200 lines or less, CI green, may still take `--role claude_same` (a fresh Sonnet session that did not build it); record it with `--same-family`. Security, money, deletion, secrets, live systems, prod or ops config, harness and CI changes and binary files keep Gemini. At 15% or less of the Gemini week, `claude_same` reviews dev, docs and tooling PRs up to 200 lines and `claude_full` larger ones, with the waiver noted; prod, infra, money and secrets PRs hold for Gemini.

Evidence: on 7 replay PRs Claude caught 9 of 12 known blockers and Gemini 10. The replay did not measure which faults both miss.

No builder session ever reviews its own PR.

Exit codes: 0 APPROVE, 1 REQUEST_CHANGES, 3 NEEDS_CONTEXT, 2 tool error.

## No heavy suites on the Mini

A reviewer never runs a full or `-race` suite on the Mini. This covers packed and tool-using reviews.

- Read the diff, the CI checks and the `cloud-verify` status on the exact head.
- A heavy repo with no suite result on that head: start a cloud verifier task (`tools/cloud-cockpit/CLOUD-RULES.md` in `ops-toolkit`, section "Cloud verifier").
- Small targeted commands stay allowed under `taskpolicy -d utility`: `go vet` on changed packages, one named test.
- `pack-review.sh` on the Mini: pass `--test-cmd` a targeted command only, and never use `--mutants` on a heavy repo (it reruns the suite up to 13 times).

## Specs carry acceptance commands

With `spec.acceptance_commands_required = true`, builder specs list the exact test commands. The builder runs them before opening the PR. The reviewer checks the diff against the spec and those results.

## What blocks

Only the kinds in `[blockers] kinds` in `policy/review-policy.toml` block merge:

- `failing-test`
- `prod-break`
- `data-loss`
- `security-hole`

Everything else is a non-blocking note.

## The round cap

`[rounds] max` in `policy/review-policy.toml` sets the cap at 2 rounds:

1. Round 1 lists every blocker together.
2. Round 2 uses the same reviewer and checks fixes only (no scope expansion). A Claude review by `pack-review.sh` that does not approve keeps its session for 7 days and prints the command that resumes it, without tools, from any directory. Give it the whole verdict and the fix diff: it saw only one of the two passes. An approval keeps nothing.
3. If a blocker still fails after round 2, cut what fails. Do not open a third round.

## Wide-rename rule

- Keep renames in a rename-only commit (no behavior edits mixed in).
- Find readers beyond grep: strings, docs, config, other repos, wire formats, and scheduled jobs.
- Change 1 target by hand, script the rest, and rerun the script on that 1 target.
- Run readers' checks after the first target, then after all targets.
- For live renames and config keys, follow expand and contract in [`skills/blast-radius/SKILL.md`](../../skills/blast-radius/SKILL.md).

## References

- **gstack** (`garrytan/gstack`): separates blocker (`CRITICAL`) findings from informational suggestions, enforces a 2-round review cap (blocking a third full review round), and adds a cross-model second opinion (`/codex`).
- **pstack** (Cursor plugins, `cursor/plugins` `pstack/skills/blast-radius`, Lauren Tan): blast-radius skill and its 5-rung "How sure are you" proof ladder (said so, pointed at the line, showed the bad case cannot happen, ran it, reproduced it in the running app).
- **superpowers** (`obra/superpowers`): isolated subagent code review with severity triage and an explicit ban on skipping review on small code changes. Whether it defines a separate mechanical-diff skip list is unconfirmed (`[needs fact]`).
- **compound-engineering** (`EveryInc/compound-engineering-plugin`): parallel subagent review with repo-owned review criteria (`REVIEW.md`) to skip mechanical diffs and classify fixes versus advisory notes.
- **Google, *Software Engineering at Google*, Chapter 22, "Large-Scale Changes"** (Hyrum Wright): atomic repo-wide changes stop scaling as codebases grow, so wide changes are automated, sharded by code owner (`OWNERS`), and each shard is tested and merged independently after coexistence and deprecation.
- **Martin Fowler, "Parallel Change"** (Expand and Contract): three non-breaking phases: expand (add the new interface or key beside the old), migrate (move readers incrementally), and contract (remove the old once unused).
- **ast-grep**: Tree-sitter concrete syntax tree structural search and replace across 20+ languages.
- **Comby**: lightweight delimiter-aware structural matching across languages and config or text formats.
- **OpenRewrite**: type-resolved semantic AST refactoring recipes, primarily for Java/JVM, C#, YAML, XML, and build files.
