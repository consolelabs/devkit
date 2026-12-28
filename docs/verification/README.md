# Verification log (proof of done) -- the canonical convention

> The kit's "Verify before proceeding" principle is only real if the verification was
> **actually run** and the run is **recorded as a re-runnable artifact**. A prose
> "Tests: passing" is a claim, not proof. This directory holds the proof.

This file is the **single canonical convention** for "is it actually done?" across every
task class. Consumer repos (e.g. ops-toolkit) point here rather than restating it.

## The spine: one scientific method, four stages

Verification is the scientific method applied to a change. Every work item moves through
the same four stages, and each stage is already a beat of the kit's existing lifecycle , the
framework names and records them, it does not add a parallel engine:

| Stage | What it is | Kit beat | Artifact |
|---|---|---|---|
| 1. Hypothesis / assumptions | what we believe is true + what would prove it false | `/kit:think`, `/kit:spec` | the spec + `test-design.md` |
| 2. Test design | the tests to run, acceptance criteria, the expected negative control | `/kit:test-plan` | `test-design.md` (written once) |
| 3. Execution | run the real flow; each run is recorded | `/kit:execute`, `/kit:verify` | `runs/<timestamp>.md` (one per run) |
| 4. Report | the recorded verdict of an execution; versioned | the run file itself | `runs/<timestamp>.md` |

The design is written **once** and is stable. Each **execution** produces its **own
immutable, versioned report** , re-running never overwrites a prior run, it adds a new one.
A skeptic re-runs any recorded execution's `Command:` and reaches the same verdict.

For COMPARATIVE claims (faster/smaller/fewer), add the optional evidence pair
(SPEC-080): `Baseline:` and `Treatment:` (same command, data, env), with
`Delta:` and `Threshold:` , a comparative verdict without the pair is INCONCLUSIVE.

## What "done" means: a proof of done has three parts

"Done" is not a claim, it is a **proof of done**: a recorded artifact a skeptic can re-run.

1. **Green, captured.** The check actually run, captured as evidence, not "tests pass" in prose.
   The capture is EITHER a text run-table (the exact `Command:`, real `Exit:` code, and output
   excerpt) OR, for visual/demo work (a UI, a rendered doc, a CLI demo), a committed **screenshot
   or GIF** embedded in the proof (`![...](path.png|gif|...)`). The gate accepts either form , a
   picture of the thing running counts as "it ran". Pick the form that fits the work-type; non-visual
   logic still owes a run-table.
   **The run-table must hold the output itself.** The gate reads the lines under an `Output:`
   slot (`Output:`, `Output (<anything>):` or a `### Output` heading; on the same line, on the
   lines below, or in the fenced block below), or the raw lines after `Exit:` inside a fenced run
   block. A typed `Exit: 0` or `Verdict: PASS` with no such lines is a claim, and the gate refuses
   it; so is a slot left empty or holding only a `<placeholder>`, `none` or `see above`.
   A video or a demo flow is linked beside the output or the image, it does not replace them.
   The captured output also reaches the reader twice more: `wrap land` builds the PR body from
   the proof file and prints the output lines in its closing `PROOF OF DONE` block.
   **Visual proof (opt-in, `[proof] visual = true`).** A behavioral diff that touches a UI file
   (`.tsx .jsx .vue .svelte .css .scss .html`) also needs one image: an upload made with
   `bin/proof-asset put <slug> <file>` (it prints the `![name](url)` line to paste; the image goes
   to the owner's R2 bucket and expires after 90 days, never into git), a committed tracked image,
   or, with `assets = "local"` in a tracked `.kit.toml`, a cached local copy. Offline, `put`
   queues the upload and `wrap land` flushes it. The committed manifest `docs/verification/<slug>/assets.json` records each digest as `sha256:<hex>`; the gate also reads the bare hex an older `put` wrote. `proof-gate.sh contract "<task>"` names the
   artifact each task type owes (SPEC-385). Off by default: nothing changes until a repo or the
   operator file turns it on.
2. **A negative control.** The same check shown to go RED when the work is reverted, so the
   green is not trivially green. A check that passes no matter what proves nothing. Produce
   it with `bash lib/gate/negctl.sh <root> "<test-cmd>" "<mutate-cmd>"` (or
   `proof-ledger.sh negctl ...`): it refuses a dirty tree, runs GREEN -> mutate -> RED ->
   restore -> GREEN, fails closed on a vacuous mutation or an unrestorable tree, and prints
   the block in the gate's grammar to paste here. Commit the change first; the restore is
   `git checkout HEAD --`. A `Verdict: FAIL` block never satisfies the gate. A RED that is
   only a load or compile error (vitest `Tests  no tests`, pytest `ERROR collecting`, go
   `[build failed]`, bash `syntax error near unexpected token`) is a FAIL too, unless
   `NEGCTL_ALLOW_LOAD_RED=1`.
3. **Reproducible.** Re-running the logged `Command:` reproduces the verdict.

For a load-bearing change, all three are required. Green-only is a weak proof.

### Visual-first: a change with a visible surface OWES a capture

Part 1 above says the gate ACCEPTS a capture. This says when a capture is REQUIRED.

A behavioral change with a visible surface owes a capture in its proof. A visible surface means
a CLI's output, a TUI, a web or desktop UI, or a rendered document. The rule is one line: if a
human could look at the change and tell whether it worked, the proof shows them.

| Change shape | What the proof owes | Form |
|---|---|---|
| Visible surface (CLI output, TUI, web UI, rendered doc) | a capture, embedded INLINE in the RUN_REPORT or proof-of-done | GIF, MP4, or freeze PNG |
| Headless or API (a library, a parser, a daemon, a schema) | the text run-table, unchanged | `Command:` / `Exit:` / output excerpt |
| Both (a daemon that also gained a status view) | both, each labelled for the half it covers | capture + run-table |

Three rules make the requirement honest rather than decorative:

1. **Inline, not linked.** Embed the capture with `![...](path)` next to the run table. A link a
   reviewer must click is a capture most reviewers never see, which is the whole problem the
   requirement exists to fix.
2. **Label what the capture does not cover.** A capture proves the surface rendered. It does not
   prove the negative control or the reproducibility clause, so a visual proof still carries
   parts 2 and 3 in text.
3. **Say so when there is no capture.** A headless change writes "headless, no visible surface"
   in place of a capture. Silence reads as an omission; the honest label reads as a decision.

**The producer is the proof-capture module (`lib/proof-capture/`, run as `$DWARVES_KIT/bin/proof-capture`), not this document.**
It makes one PNG from a page (`run page`) or one GIF from a terminal tape (`run tape`), headless,
on a throwaway profile; `proof-gate.sh contract` names the command in its `capture:` line when
`[proof] visual` is on. It does not click through a flow, a report or a generated file: for those,
a hand-recorded capture that meets the three rules above satisfies the contract. This section
states the contract; the image rules in `proof-ledger.sh check` enforce it only where
`[proof] visual` is on, so treat it as the standard a reviewer holds you to everywhere else.

**Where the captures end up being read:** `mega runs` renders every RUN_REPORT, proof-of-done,
and verification run across the registered estate into ONE static HTML page of run cards, with
each report's own captures embedded inline (SPEC-215). A proof that carries a capture shows a
picture there; a proof that carries none shows an honest text card. That page is the reason the
inline rule matters.

## The proof as text (the default)

The proof stands in the text of the pull request, not in a new file. The squash merge writes that text into the
commit, so the proof stays with the change and no folder grows. The text is the captured run of part 1 and the
negative control of part 2, under one heading:

````markdown
## Proof
Commit: <sha the check ran on>

Command: bash tests/test-retry.sh
Exit: 0
Output:
  12 passed, 0 failed
Verdict: PASS

## Negative control
Command: bash tests/test-retry.sh
Exit: 1
Output:
  FAIL a timeout is tried again
Verdict: RED
````

**Where it can stand.** Before the pull request exists, in the branch description. The gate takes the first of these
that holds a whole proof; halves are not added up:

| When | What the gate reads |
|---|---|
| a push, a new pull request | the text the command gives (`--body-file`, `--body`), the branch description, a file, then the text of the open pull request |
| a merge | the text the command gives, the text of the pull request, a file |

```
git config branch.<branch>.description "$(cat proof.md)"
gh pr edit <branch> --body-file body.md
```

The branch description does not count at a merge: it stays on one machine and no commit keeps it. `wrap land` uses it
as the body of the pull request it opens when the branch has no proof file.

**The rules of a file hold**, and three more:

- The section starts at `## Proof` and ends at the next heading of level 1 or 2. A heading with the words
  "negative control" does not end it. An HTML comment does not count, nor does a heading or an empty form.
- Where a negative control is owed, the text shows its red run: a `Verdict: RED` line or an exit code that is not 0.
- `Commit:` names a commit of this branch, and no code changed after it. Without the line the gate gives a note. With
  a wrong one it stops and names the files. A plain merge of the default branch, and a change to documents alone,
  leave the proof valid.

A body file counts only when nothing else in the same command writes it: the gate reads it before the command runs.
Write the file first, then merge in a call of its own.

**Without a network** the gate waits 4 seconds at a push and 10 at a merge, and a failed look is not a proof. It asks
GitHub only when no text or file at hand holds one. Nothing in a text is ever run.

**The setting.** `place` in the table `[docs.proof]` says where `/kit:verify` writes. It stands in the `kit.toml` that
Repokit reads, else in `.kit.toml`. `gate proof-ledger place` prints it.

| Value | `/kit:verify` writes | A new proof file |
|---|---|---|
| `text` (the default) | the text | counts; Repokit gives a tip |
| `text-only` | the text | counts for the ship gate; Repokit refuses it |
| `file` | a file | counts |

The ship gate takes a text and a file in every repo. Another value acts as `text` with a note and stops nothing.

## Layout of a proof file: one design + a runs/ directory per work item

```
docs/verification/<slug>/
├── test-design.md          # stage 1+2, written once: hypothesis, assumptions,
│                           #   test design, acceptance criteria, expected negative control
└── runs/
    ├── 2026-06-09-0142.md  # stage 3+4: one execution = one immutable versioned record
    └── 2026-06-09-1530.md  #   (re-run -> a new file, never an overwrite)
```

`<slug>` is the feature branch name minus its `type/` prefix (same slug as the spec and
`docs/implementation-notes/<slug>.md`). The older flat shape `docs/verification/<slug>.md`
(append-entry, one file) is still accepted by the gate. Write files only where the repo asks for them (`place = "file"`).

**One deliberate exception: `docs/verification/rejected-findings.md` (SPEC-144).** Every other
file directly under `docs/verification/` is a proof-of-done record scoped to one work item's
slug. `rejected-findings.md` is not: it is a cross-cutting, ever-growing, consulted-at-runtime
memory (the review surfaces' rejected-findings ledger), with no owning slug and no immutable
"one record per run" shape. It lives here rather than under `docs/decisions/` because the
sub-goal contract that created it names this exact path; treat it as the one named exception
to the per-slug convention above, not a precedent for a second one.

## Three homes: repo-root layout, co-located proof-of-done.md, or a tool's own verification dir (ADR-0026)

A proof has three equally-valid homes. Pick per context:

- **Repo-root** `docs/verification/<slug>/{test-design.md, runs/}` , the default for a feature
  branch with no single tool home.
- **Co-located** `tools/<name>/docs/proof-of-done.md` , first-class for a tool in a `tools/<name>/`
  monorepo, so the proof travels WITH the code it proves. Optional `tools/<name>/docs/runs/<ts>.md`
  (immutable history) and `tools/<name>/docs/test-design.md` sit beside it.
- **Tool verification dir** `tools/<name>/docs/verification/<slug>.md`, or set-wise
  `tools/<name>/docs/verification/<slug>/` , the repo-root convention rooted under the tool
  instead of the repo root, for a monorepo tool that keeps its own `docs/verification/` folder.

**The filename is load-bearing.** The gate's only co-located match is a file literally named
`proof-of-done.md` (regex `(^|/)proof-of-done\.md$` in `lib/gate/proof-ledger.sh`); a co-located `runs/`
directory is invisible to the gate. So a co-located canonical proof MUST be the `proof-of-done.md`
file itself and MUST carry the literal gate markers (`Command:`, `Exit:`, `NEGATIVE CONTROL`,
`rollback` / `[UNAVAILABLE`) in its body.

**Generators write run ledgers, never the canonical.** A prover script (a `prove.py`-style "run the
real commands and capture the results" helper) writes immutable, accumulating records under
`runs/<ts>.md`; the canonical `proof-of-done.md` is hand-authored and only references the latest
ledger. A generator that targets `proof-of-done.md` itself clobbers the review layer on every run
(found live: a consumer tool's prover overwrote the hand-authored canonical; the fix was a
one-line output-path change). Corollary for multi-feature tools: ONE `proof-of-done.md` per tool,
structured as a feature index, because per-feature names like `proof-of-done-<feature>.md` do not
match the gate regex and are invisible to it.

For the kit's OWN runs (a `rid`'s gate/run ledger, `lib/gate/gate-ledger.sh`), the generator is
`lib/gate/proof-table-gen.sh <rid>` (SPEC-132): it renders the confirmation table from
`logs/runs/<rid>.log` under `docs/verification/generated/<rid>.md`, hard-refuses any out-path whose basename is
`proof-of-done.md`, and surfaces sub-goal 01's `caught=`/timing marker when present, degrading
gracefully when absent. **Honesty note:** today the only call site that emits the OUTCOME
marker (SPEC-129) is `hooks/ship-gate.sh` at the ship boundary, so the generated Caught/Duration
columns reflect the Ship phase only, not a per-phase measurement across the whole run, no
matter how many phases the ledger otherwise records. WORKFLOW.md "## Gate ledger and ship
enforcement" states this scope alongside the marker's own convention.

### Optional table-first review layout

Any proof (either home) MAY use a **table-first** layout optimized for a reviewer scanning top-down,
instead of the run-log shape below. The tables are the human surface; the run-detail section keeps the
literal markers and each run's `Output:` lines (a table cell that says PASS is not captured output), so
the gate is unaffected:

```markdown
# Proof of done: <name>
Profile: tool-build|feature|eval   Proof class: stateful|behavioral|inert

## 1. Acceptance criteria     | # | Criterion | Status | Evidence |   (the AC table, at the top)
## 2. Implementation          | Aspect | Detail |   (What / Where / How it runs / Reversibility)
## 3. Confirmation (runs)      | Run | When (ISO+tz) | Command | Exit | Verdict |
## 4. Run detail               ### R1 GREEN — Command: … Exit: … Verdict: PASS
                               ### R2 NEGATIVE CONTROL — … ; ### R3 ROLLBACK/RESTORE — …
## 5. Reproduce                `<idempotent re-run command>`
```

### Work-type dialects (one spine, the body adapts)

| Work-type | Confirmation shape | extra |
|---|---|---|
| one-shot CLI / data tool | green run + negative control (revert -> RED) | reversibility = git revert / N-A |
| stateful daemon / service | green = liveness; negative control = kill -> down; restore = rollback | topology (what runs where) |
| recurring action / loop / workflow / cron | an append-only run ledger (row + detail per execution) + a liveness/monitoring signal | schedule + monitored signal |
| eval / experiment | a thin pointer to `experiments/<slug>/TEST-REPORT.md` (the single source of measured numbers) | numbers never copied out |

Worked reference: ops-toolkit `tools/{zedra-deploy,growatt-pull,spec-to-cli}/docs/proof-of-done.md`
(SPEC-016). New work uses the directory layout OR the co-located `proof-of-done.md`; both are first-class.

## Three profiles of one spine (not three reinventions)

The three task classes differ only in what `test-design.md` holds and the shape of a run
report. The location and lifecycle are identical , one grammar, three dialects:

| Profile | `test-design.md` holds | a `runs/<ts>.md` holds | owning skill |
|---|---|---|---|
| **eval / experiment** | suites, metrics, the falsifiability check | a TEST-REPORT version (generated numbers) + provenance | `tool-eval-experiment` |
| **tool build / port** | Definition of Done, acceptance criteria, the proof-script command | a recorded live run of the real commands | `ops-tool-shape` Done gate |
| **feature / goal** | the test-plan derived from the spec | a `/kit:verify` run + its negative control | devkit |

The three profiles are **siblings**, not rivals: the eval/experiment profile (worked example
`ops-toolkit/experiments/codebase-tool-benchmark/`) is the research-paper twin of the
feature profile's proof of done. The experiment's **falsifiability check** and the feature's
**negative control** are the same idea (a check that cannot fail proves nothing). The
experiment's single-source GENERATED numbers and the kit's `COUNTS.md` are the same idea (a
figure is generated once, never hand-typed into N docs where it drifts). Keep the profiles
distinct in JOB
(confirmation vs comparison); do not grow a build system for a one-line change, nor a
benchmark for a verification log.

## Risk classes: where the discipline lands

A task's **proof class** decides what "done" needs. Classify with `lib/gate/proof-gate.sh class
"<task>"`; it suggests, a human can override.

| Proof class | What it is | Proof of done required |
|---|---|---|
| **stateful** | deployment, migration, anything touching data / persistent state | Exercise the REAL flow on a copy or dry-run, record it, AND note rollback / reversibility. Never "done" without a recorded run + a rollback path. |
| **behavioral** | implementation that changes behavior (a feature, a logic fix) | Run the REAL primary flow end-to-end (the path the change adds), record it, AND include a negative control (revert -> RED -> restore). |
| **inert** | docs, comments, cosmetic, pure text; a diff made only of `*.md`/`*.txt`, `.kit.toml`, and documentation or asset files under `docs/` | Exempt. Record `[PROOF OF DONE: exempt -- <reason>]`. No run. |

- **Run the real primary flow, not a proxy.** The recorded run must exercise the actual
  path the change adds, not a tangential green test that happens to pass.
- **Stateful needs reversibility.** If a flow cannot be exercised here, record
  `[UNAVAILABLE: <reason>]` rather than faking a run.
- The exempt marker is honest, not a loophole. Marking a behavioral/stateful task exempt is
  a finding, not a pass.

## The verify contract: a bounded quality loop

Stage-3 execution for a load-bearing change runs as a **bounded quality loop** on the kit's
existing reviewer dispatch (`/kit:verify`, `/kit:review-team`) , not a new orchestrator:

- **Produce -> critique -> revise.** A producer makes the artifact; a **distinct** reviewer
  (never self-review) adversarially critiques and lists actionable findings.
- **Bounded.** The loop stops when findings reach zero (`clean`) OR `[rounds] max` in
  `policy/review-policy.toml` is hit (see `docs/standards/review.md`). It never runs unbounded.
- **Falsifiable, machine-readable verdict.** Each round's reviewer ends with a verdict
  marker `[[QL-VERDICT round=N clean=BOOL findings=K]]`. Across rounds the finding count
  must **strictly fall** , a loop where findings do not decrease is a finding, not a pass.
- The final `runs/<ts>.md` records the converged verdict + the round-by-round finding counts.

## Enforcement: the ship/merge gate (advice becomes a wall)

`lib/gate/proof-ledger.sh` (wired into `hooks/ship-gate.sh`, ADR-0025) is a **gate at the
ship/push boundary**: a behavioral or stateful change cannot ship without a matching, fresh
proof of done. It keys off the **branch diff**, not a spec, so it fires the same whether the
work came through `/kit:execute` or a freeform `/goal` loop. Properties:

- **Opt-in per repo.** Engages only where this `docs/verification/README.md` exists.
- **Fresh proof only.** A file must be one the branch itself added/modified; a text names its commit.
- **Committed files only.** The gate reads a proof file, and any image a proof embeds, from the pushed commit.
  An untracked, staged or unstaged proof does not count: commit it, then run `check`.
- **Set-wise for the directory layout.** A `<slug>/` work item is satisfied when, ACROSS its
  files, there is both a green run AND a negative control , the two may live in different
  `runs/` files. Same rule for a tool's own `tools/<name>/docs/verification/<slug>/` group. A
  flat `<slug>.md` or `proof-of-done.md` is still validated per-file.
- **Honest passes.** Inert passes with no ritual; stateful passes with a rollback note or
  `[UNAVAILABLE: reason]`.
- **Logged override, never silent.** `bash lib/gate/proof-ledger.sh override <slug> "<reason>"`
  leaves an audit trace. There is no silent bypass.
- **Fails open on ambiguity** (no repo, empty diff, missing tooling) so a gate bug never
  blocks unrelated work.

### Deployable-done (ADR-0028, reusing ADR-0025)

DEPLOYABLE work is anything that runs somewhere: a service, a daemon, a feature behind a flag, or
any change `lib/gate/proof-ledger.sh classify` puts in its `stateful` class (deploy / rollout /
production / migration / schema / database / persistent-state signals in the diff or commit
subjects). For deployable work, `done` = **a deploy-proof + a UAT/acceptance run**: the ADR-0025
stateful proof shape (a recorded run with `Command:`/`Exit:` AND a `rollback` note or
`[UNAVAILABLE: reason]`) PLUS a UAT/acceptance line recording that the change was exercised in the
target environment and accepted. This is enforced at ship by the same `hooks/ship-gate.sh` ->
`proof-ledger.sh check` wall every stateful change passes through, or needs a logged override
(`~/.claude/devkit/bin/gate proof-ledger override <slug> "<reason>"`). Inert, library,
refactor, and docs work (`inert`/`behavioral` classes) is unchanged and owes no deploy-proof or UAT.

## test-design.md shape (written once, stage 1+2)

> **Quality bar for what goes in it:** `docs/verification/test-design-standard.md` , the
> coverage rule (every AC -> a test), the test ladder (smoke -> unit -> integration -> live ->
> adversarial), falsifiability (a negative control per load-bearing claim), the one-source /
> three-roles split, and the pre-done sign-off checklist. The matrix lives in `test-design.md`;
> `runs/` are the records; a report is an index, never a copy.


````markdown
# Test design -- <slug>
Profile: eval | tool-build | feature
Proof class: stateful | behavioral | inert

## Hypothesis / assumptions
- What we believe is true, and what we are proving.
- What would prove it FALSE (the falsifiability hook, stated up front).

## Test design
- The tests / flows that exercise the real change (acceptance criteria, one per line).
- The expected negative control: which revert should turn the check RED.

## How to re-run
- The exact command(s) a skeptic pastes to reproduce any run.
````

## runs/<timestamp>.md shape (one immutable record per execution, stage 3+4)

````markdown
## YYYY-MM-DD HH:MM <VERDICT> -- <slug> [green | negative-control | integration | phase-N]
- Command: `<exact, re-runnable command>`
- Exit: <integer exit code>
- Output (excerpt):
  ```
  <the decisive lines: pass/fail counts, the failing assertion, the QL-VERDICT marker>
  ```
- Verdict: PASS | FAIL | INCONCLUSIVE | RED-as-expected | [NO EXECUTABLE CHECK: <reason>]
- Note: <optional one line, e.g. which AC this covers, or the round-by-round finding counts>
````

Rules:

- **`Command:` is the real, pasteable command**, not a description. If it cannot be copied
  and re-run, it does not belong on that line.
- **`Exit:` is the captured exit code**, the actual `$?`, not a retyped guess.
- **`Output (excerpt):` is real captured stdout/stderr**, trimmed to the decisive lines.
  Never fabricate or paraphrase output.
- **The no-check path is explicit.** Write `[NO EXECUTABLE CHECK: <reason>]` rather than a
  fake PASS. A false PASS is a worse failure than an honest no-check.
- **A run file is never overwritten.** A re-run is a NEW file (new timestamp). History is the
  point.

## Test plan coverage map (owed when the spec has a `## Test plan`)

When the active spec carries a `## Test plan` matrix (`/kit:test-plan`), the proof of done
owes a **coverage map**: a `## Test plan coverage` section, in the flat `<slug>.md` or in any
file of the `<slug>/` directory layout, mapping **each matrix row** to the run that exercised
it, or an explicit skip reason:

```markdown
## Test plan coverage
| Row | Run / skip reason |
|---|---|
| 1 | R1 (runs/2026-08-10-0912.md) |
| 2 | R2, negative control |
| 3 | skipped: environment-only case, covered by row 1's revert leg |
```

`Row` is the matrix row's `#` cell; when the matrix has no numeric `#` column (the older
`| Category | Case | How |` dialect), it is the row's ordinal, counted top to bottom. A skip
is honest, not a loophole: name the reason, the same rule as the exempt marker above.

The ship-gate **WARNS, never blocks** (detect-not-dictate) when the spec has a test plan but
no proof doc for the slug carries the map, or the map leaves matrix rows unmapped. Check by
hand with `bash lib/gate/proof-gate.sh coverage <spec> <proof.md ...>` (`OK` / `NO-MAP` /
`UNMAPPED: <rows>`). A spec with no `## Test plan` owes nothing new.

## Who writes it

With `place = "text"` each of them adds to the `## Proof` text; with `place = "file"` to the files above.

- `/kit:execute` , appends a run record for the end verification pass and at completion.
- `/kit:verify` , the read-only on-demand check records each run, drives the
  quality loop, and produces the negative control. Writing the record is the point, not a
  change to the artifact under test.
- `task-verifier` (agent) , reports a `Verification record` block in its verdict; the
  orchestrator transcribes it. The agent is read-only on code.

## Negative control (a green check is only proof if it can fail)

Record a negative control at least once per change: in a throwaway `git worktree` off the
merge-base, revert the implementation, run the same command, confirm it FAILS, then discard
the worktree (the shared checkout is never reverted). Record the RED run as its own
block with verdict `RED-as-expected` and the real failing exit + excerpt. This is
the difference between "it passes" and "it would have failed without the work."

Source: extends ADR-0005 (verify-then-trust), SPEC-041 (the implementation-notes log),
SPEC-042/044/045 (proof of done + task-type contract + consumer-repo enforcement). This adds
the scientific-method spine, the per-work-item directory layout, and the quality-loop verify
contract on top of that lineage.

## Harness rules from the repokit template

- Keep no hand-edited index or proof counts in `docs/verification/` (`INDEX.md`, `index.md`, `MATERIAL-INDEX.md`). Generate an index on demand with `bash scripts/proof-index.sh`; `pr-shape` refuses hand-edited proof index files unless the PR body carries `proof-index-ok: <reason, 10+ characters>`.
- A negative control block that ends `Verdict: PASS` is also accepted when the same block records a line-start non-zero `Exit:` line (for example `Exit: 1`). A bare `Verdict: PASS` with `Exit: 0` fails.
- `scripts/negative-control.sh` (formerly `scripts/negctl.sh`) takes `--timeout <seconds>` for a break that might hang.
- For features or scripts that read or drive external binaries, OS UIs, or live services (VER-06, opt-in), declare `External target: <surface>` (or `## Real-target smoke check` / PR body `external-target: <surface>`) and include either a `Real target: <name>` command block (no mock/fixture/synthetic placeholders) or a specific `## Not proven` explanation (10+ characters).
- An absence check (secret scan, leak scan, forbidden-marker check) also needs a planted positive control, so a broken search cannot pass.
- A wrapper script that runs another test tool exits non-zero when the captured log holds a failure, even if the wrapped tool exited 0.
- For code that keeps state across runs or reads structured input, test two runs with different settings and one malformed input.
- Before the first verification run, write down the verdict rule (what counts as `FAIL`), where unrelated edge cases go (follow-up issues), and the round limit (default 3 fix/review rounds).
- Run the full-suite verification step alone on the machine, with no parallel builds competing for disk, CPU or locks.
- Do not wrap an unexplained failure in retries. Retry only a step with a documented cause, with a fixed cap and a log line on every retry. Timing bounds warn on shared runners and fail only when hardware timing is on (`REPOKIT_STRICT_TIMING=1`).
