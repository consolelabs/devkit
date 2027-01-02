# gate

The **Check stage's** engine (ADR-0034, stage names per the 2026-07-18 amendment: Shape / Build / Watch / Check / Reflect; formerly "Govern leg"). Every
phase boundary in the kit routes through this module. It is what makes a lane a *contract*
instead of a suggestion.

Three things here can actually stop you: the lane gate (`gate-ledger.sh`), the proof gate
(`proof-ledger.sh`) and the dispatch gate (`dispatch-gate.sh`). `hooks/ship-gate.sh` also holds
a few rules of its own (default-branch push, DO NOT SHIP verdict, fixture identities, the
hard-path floor). Everything else here observes, classifies, or nudges. Which claims are real
blockers, and what enforces each, is `docs/reference/hard-rules.tsv`.

```
     kit.toml [lane.<name>] (lane-data.sh)       the branch diff
                    |                                  |
                    v                                  v
        gate-ledger.sh  (the LANE gate)      proof-ledger.sh  (the PROOF gate)
        "did every required gate run?"       "is there a fresh proof of done?"
              fails CLOSED                         fails OPEN
                    \                                  /
                     `------> hooks/ship-gate.sh <----'
                                 (exit 2 = block)
```

The proof gate is diff-keyed and spec-independent. The lane gate keys on the spec's `Lane:`
(and on the diff's hard-path floor), so both fire the same whether the work came through
`/kit:execute` or a freeform `/goal` loop. Both are off until `[gate] proof_of_done` and
`[gate] lane_gates` are on (see "Turning a gate on").

## The callables

Entry point is `bin/gate <verb>` (stable; SPEC-184). It forwards to `gate.sh`, which owns the
verb grammar and adds no logic. Call any script directly by path too; both work.

| Verb | Script | What it does | Can it block? |
|---|---|---|---|
| `gate ledger` | `gate-ledger.sh` | The lane gate + the run ledger. Records every gate decision, checks a run for completeness. | **yes** (`check` exit 1) |
| `gate proof-ledger` | `proof-ledger.sh` | The proof-of-done gate. Classifies the branch diff, demands a matching fresh proof. | **yes** (`check` exit 1) |
| `gate dispatch` | `dispatch-gate.sh` | Disjointness gate for `/kit:dispatch`. Two goals run in parallel only if their `## Touches` globs are provably disjoint. Also the drift guard. | **yes** (serializes / exit 1 on drift) |
| `gate policy` | `gate-policy.sh` | The `[gate]` on/off reader (opt-in: on only when the key resolves to `true`). `enabled <key> [root]` exits 0 when a gate is on for that project. Hooks call it instead of reading config. | no |
| `gate proof` | `proof-gate.sh` | Classifier, not a gate. `class`, `requirement`, `classes`: task description to proof class + the artifact that work-type owes. `contract "<task>"`: what that work-type owes (with `[proof] visual` on it adds a `visual:` line and, for a ui page or a tui task when the proof-capture module is present, a `capture:` line naming the command that makes the artifact). `skeleton <slug>`: a fillable `docs/verification/<slug>.md` on stdout. `coverage <spec> [proof.md ...]`: which spec criteria a proof covers. | no |
| `gate redteam` | `redteam-gate.sh` | Records one rung-4 redteam round (GATE, TOKENS and OUTCOME lines in one call) so the rung-4 cost is measurable. Missing `cost=` is rejected. | no (rc 64 on bad arguments) |
| `gate coverage-delta` | `coverage-delta.sh` | Advisory. Source lines moved but test lines did not? Warn. | no (always exit 0) |
| `gate mutation-smoke` | `mutation-smoke.sh` | Advisory. Mutates a changed line, re-runs the suite. A surviving mutation means the suite does not bite. | no (always exit 0) |
| `gate front-door` | `front-door-advisory.sh` | Advisory. `check <root> [base]`: a push changed a path a skill lists in `metadata.front_door` without touching that skill's folder? Runs `skill-manifest check --base` and prints a `[front-door]` line per drifted path. `ship-gate.sh` calls it from `_floor_check`, so only on a push every blocking check allowed and only when the pushed commit is HEAD; the lines ride the exit-0 `systemMessage` beside the hard-path notices, framed as data and cut at 300 chars. The binary is killed after `FRONT_DOOR_TIMEOUT_S` (default 5). Silent when no `skills/*/SKILL.md` declares `front_door`, or `skill-manifest` is missing (`SKILL_MANIFEST_BIN`, else PATH). Only the front-door diff class is shown. | no (always exit 0) |
| (by path) | `recheck-sample.sh` | `decide <rid> [N]`: should `/kit:execute` recheck this run's end-verifier PASSes? Keyed on the rid, records the decision. | no |
| (by path) | `check-edit.sh` | `<base> [files]`: did the build edit or weaken its own check? Prints `check-edited:` / `check-weakened:` lines. | no (always exit 0) |
| `gate proof-table` | `proof-table-gen.{sh,py}` | Generates a run-table from a rid's ledger. Refuses to write `proof-of-done.md`. | no |
| `gate verify-counts` | `verify-counts.sh` | Regenerates `docs/verification/COUNTS.md` from live suite runs. (`verif-counts`: legacy alias) | no |

### The lane gate (`gate-ledger.sh`)

The single source for "which gates does this lane require" is the **`[lane.<name>]` blocks in
`kit.toml`**, read by `lane-data.sh` (project `.kit.toml` when tracked and clean, then the
operator overlay, then the kit root). A phase in `phases` and not in `light` is required.
`docs/WORKFLOW.md` carries the human-readable matrix, projected from that data and checked by
`doc-projection-check.sh`; code never parses it.

```bash
rid=$(gate ledger rid)                       # branch slug, `type/` prefix stripped
gate ledger required full                    # the lane's required gate keys
gate ledger record "$rid" Build ran "note"   # a gate decision
gate ledger check full "$rid"                # exit 0 iff every required gate's latest row is ran|override
gate ledger progress "$rid" full             # step k/n + checklist
gate ledger inherit "$rid" full --from <spec-rid>   # a task branch carries its spec's gates
gate ledger record-batch "$rid" full think=ran:"design PR" reflect=override:"at wrap"   # several gates, one call
gate ledger override-all "$rid" "<reason>" --lane full --kit-lanes   # one audited reason for every missing required gate
```

### Recording many gates at once

`record-batch <rid> <lane> [--evidence-default "<text>"] <phase>=<ran|skipped|override>:<evidence> ...` is for a build whose design phases ran elsewhere: another repo, another host, or an approved design PR. It opens the run with `start` when no ledger exists, or corrects it with `start --amend` (keeping the classified lane, type and repo of the last START line). It then records each named phase through `record` or `override`, so the line format, the grill-skip reason enum and the distinct-override-reason guard apply unchanged. Last, it runs `check <lane> <rid>` and exits with that status, so 0 means the lane is complete.

Each item carries its own evidence. `--evidence-default` fills any item with none. The whole set is replayed against a scratch ledger first, so a refusal writes nothing, START line included: an unknown phase, an unknown state, a phase given twice, or empty evidence exits 64, and a reason reused across two overrides exits 65 (give each override its own evidence). Unlike `plan-record`, only the named phases need a line. Unlike `inherit`, the evidence is the caller's word and no parent ledger is read.

### Task branches under a validated spec

A multi-task spec passes its spec-level gates once, on its own rid: the required ones of the full lane up to the build, which are spec, validate and test-plan. Each task branch is its own rid, and the ship-gate checks the full lane on it. `inherit <rid> full --from <spec-rid>` writes one `override` line per spec-level gate, with the reason `inherited from <spec-rid>: <phase> ran there at <ts>`. It refuses, and writes nothing, unless the LAST GATE line for every one of those phases in the spec rid's ledger is `ran`. Build, review, docs, ship and reflect are never inherited.

What it attests: a `ran` line is the last line for that phase in the named parent's ledger on this host. It does not attest approval, or that the task belongs to that spec. The verb is lead-only; no command, hook or skill calls it. A parent that itself inherited is refused, with the real spec rid named. A child that already inherited from a different parent exits 65. Re-running the same call is a no-op per phase already written. v1 serves the `full` lane only and reads the kit-root lane data, the same as the ship-gate's hard-path floor.

Records are append-only, redacted (no command bodies), and one physical line per call
(`oneline()` collapses newlines, because a forged `| ran |` line would otherwise make
`check()` believe a gate ran).

`actions <rid> <prefix> [--count]` is the read side of `action`: it prints the text of this run's ACTION lines that equal `<prefix>` or start with `<prefix> ` (so `sha=abc` never matches `sha=abc123`), or with `--count` how many. A missing ledger gives nothing, or 0. A loop that must resume from its own record uses it: greenlight counts `greenlight-retry sha=<head>` lines to rebuild its per-commit retry budget.

### Ledger line grammar

```
TS | START   | lane=.. classified=.. type=.. repo=..
TS | GATE    | <phase> | ran|skipped|rejected|override | [reason] [| via=<source>]
TS | ACTION  | <text>
TS | TOKENS  | in=N out=N cache_read=N cache_create=N [cost=N]
TS | DEBT    | significance=.. worthiness=.. verdict=.. [response=..] [reason=..]
TS | OUTCOME | <phase> | start|end | at=<epoch> [caught=<bool> dur_s=N]
TS | MUTATION| verdict=flag|clean|skip [k=v ...]
```

| GATE state | Meaning | Satisfies `check()` |
|---|---|---|
| `ran` | the gate ran | yes |
| `override` | the gate was waived with a logged reason | yes |
| `skipped` | a deliberate skip, or an incomplete round | no |
| `rejected` | a validate round closed NEEDS-REVISION | no |

An `override` row ends in a `| via=<source>` field naming the writer: `hand` (the `override` verb), `plan` (`plan-record`), `batch` (`record-batch`), `inherit` (`inherit`), `all` (`override-all`), `lane-lower` (`start --amend --lower`). The reason stays field 5. A row written before the field existed has none and reads as `hand`. A trailing `| via=` typed into a reason is dropped, so only the verb stamps it. Readers that join fields 5 to the end strip a trailing ` | via=<token>`. The dashboard `override-rate` alert counts `hand` and `all` overrides on required phases.

`check()` decides on each required phase's LATEST `| GATE |` row, so a later `skipped` or
`rejected` undoes an earlier `ran`, and a later `ran` clears a rejection. Ledgers written before
`rejected` existed carry `skipped` with a `NEEDS-REVISION:` reason; they read as before.

**The load-bearing invariant:** only a `| GATE |` line in state `ran` or `override`, as the
phase's latest row, satisfies `check()`. Every other marker is *additive*, meaning `check()` / `override()` / `descent()` and
the ship-gate all ignore it (they key on `$2=="GATE"`). A TOKENS, DEBT, OUTCOME or MUTATION line
can never fake, satisfy, or mask a gate. Keep that property when adding a marker verb.

### A proof that stands in text (`proof-text.sh`)

`hooks/ship-gate.sh` collects the texts (the command, the branch description, the pull request), and `proof-ledger.sh check --texts` judges each with the rules of a file plus the ones in `docs/verification/README.md`, "The proof as text". `proof-text.sh` holds the readers: the section, the `Commit:` line, what changed after it, and the text a command gives. A wrap verb merges with a text of its own, so it hands that text to the hook in the payload field `.proof_text`, and the hook then asks GitHub nothing. **What the gate does not see:** the text can change on GitHub after the gate read it, and a body the shell makes (`--body "$X"`) is not a text for the gate.

### The review verdict rule (`ship-rules.sh`)

**Stage.** `hooks/ship-gate.sh` runs the proof-of-done check and the ledger-completeness rules (required lane gates, the `Lane:` header, validate-by-size, the hard-path floor, the full-lane notes file) as blocks at merge: a PR merge in an agent's shell, or `KIT_SHIP_GATE_STAGE=merge`, set by the wrap verbs (mega-merge runs the same rules directly). A push of one feature branch that the push parser fully reads, `--force-with-lease` included, gets the same gaps as a notice and goes through, so a PR can open for CI and review. Any other push that passes the parser keeps the blocks.

**How a merge is found.** `merge-refs.sh` reads the raw text of the call, not its shell meaning: `gh pr merge` or a `pulls/<n>/merge` API path anywhere in it counts, inside a function, a loop, `xargs`, `npx -c`, `tmux send-keys` or a script written in the same call. The PR number must be written out; the hook asks `gh` for that PR's head commit and checks the commit. It first fetches the default branch, so a proof that another PR already landed does not count for this one; when the fetch fails, or gives no answer in 10 seconds, the merge is refused. All network calls of one run together get 18 seconds, under the 30 seconds after which Claude Code stops a hook and lets the command run. `-R` and `--repo` count only as real arguments, never in a message or a comment. `gh pr merge` with no number passes to the check only when nothing beside it can change the branch. Every `gh api` call that writes (`PUT`, `POST`, `PATCH`, or fields with no method) must write out its whole address: with a variable, a substitution or a pattern in it the call is refused, whatever the address is for. A commit status is the one exception: `repos/<owner>/<repo>/statuses/$SHA` passes when the call itself makes the variable certain. That means it is set once, as its own step, to a commit id, to `$(gh pr view .. --json headRefOid -q .headRefOid)` or to `$(git rev-parse HEAD)`, and no command in the call could set it another way. The owner and the repo must be written out. `DELETE` and reads are free. A merge with no certain PR, a push in the same call, a graphql merge, `/merges` and a change of the default branch ref through `gh api` are refused, and the message says to run the merge as its own call. A call that only mentions a merge (a commit message, a search, `orca orchestration` text, a file it writes) passes when every command in it is on a short list of programs that never run their text. The marker and the `[gate]` switches are read at the default branch and the merge base, never in the checkout.

**What the gate does not see.** A merge from the GitHub web page runs no hook. Auto-merge that was turned on for a proven head also merges a later commit that has no proof. In a checkout whose `origin` is a fork, a merge with `-R <upstream>` counts as another repo's PR and is not checked. A session that starts outside the repo can hide a push behind a later or variable `cd`. A `gh` alias or a script saved by an earlier call is not read, and neither is a whole command that a substitution prints. Branch protection on the server is the backstop for these.

**What stops a push.** `push-refs.sh` names the branch a command pushes and fails closed: a push is read only when it is the whole call, with fd redirects and one pipe into `tail`, `head`, `cat` or `grep` allowed beside it. Anything else (a second step, a variable, a wrapper, `--all`, `--mirror`, a plain force push, several branches) is refused in an adopted repo with lane gates on. A push that lands on a default branch is refused in any repo.

**When git's own hook decides.** Git hands a `pre-push` hook the exact refs, so a hook needs no shell parsing. Where a guard of the default branch is proven active, the gate stops guessing: a push that `push-refs.sh` cannot read goes to that hook. `push-guard.sh` gives the verdict. Still refused:

1. a push that the parser did read, onto a default branch;
2. a call that runs a push and names a way to skip or swap the hook: `--no-verify`, `core.hooksPath`, a `hook.*` or `include.*` config, `GIT_CONFIG*`, another `HOME`, `env -i`, `git send-pack`, `--git-dir`, a path under `.git/` (the list is `off_switch`). It is read in the command as written, heredoc texts included;
3. a call with a step that runs `ssh`, `sudo`, `su`, `doas`, `docker`, `podman` or `kubectl`: the guard is proven for this machine and this user only;
4. a plain force (`--force`, `-f`, a `+` refspec) that the gate cannot read.

Text that only quotes a push (a search, an `echo`, a commit message, an `orca orchestration` message) is not a push and passes. When that text flows through a pipe or a redirect into a program or a file, it counts as a push.

The other checks of the gate still run. They read the branch when the parser did name it, else `HEAD`. For a push of another branch that the gate cannot read, they wait for the next step. The merge gate checks the head of the PR for a fixture identity, a missing proof, a hard path and a stale trust pin. It reads the spec at that head too, wherever the merge runs: a `DO NOT SHIP` verdict, a missing `Lane:` header, missing notes or missing lane steps refuse the merge, and a copy of the spec in the checkout does not count. When the head is the checked-out commit, the spec file on disk is read. A spec that git cannot read refuses the merge. The CI of this repo pins the doc tables, `FEATURES.md` and the trust pins.

**Accepted limits.** The gate protects against a careless call, not against one that hides a push on purpose; git's hook is the real guard. Not found: `printf -v` or `exec -a` and `exec -l` tricks that change `HOME`, the `PATH` or the whole environment; a variable in a `cd` that leads to a repo with the hook switched off on purpose; an `includeIf` that matches only through a symlink; a step that moves a parent folder of a hook in the work tree; a script that the call runs; a skip word put together from pieces.

| Guard | Proven when |
|---|---|
| Config hook (git 2.54 or later) | the global or system config registers it for `pre-push`, `git hook list` in the repo does not show it as disabled, and its command is the path of one script, with no space or shell character in it, that holds the line `# guard: default-branch-push v1` (`GUARD_ONLY=1` may stand in front). It holds in every repo, whatever `core.hooksPath` says. A call that changes the `PATH` or names a git by its path needs every known git to be new enough, and no other git |
| Repo hook | the hook that git runs in the repo holds the line, or chains to one that does. It holds in that repo only, so each `cd` and `git -C` must be written out. A hook that is a file of the work tree counts only when the call has no step that changes the tree |

Both are read from disk and from git for each push. With no proven guard, nothing changes: the gate refuses what it cannot read.

To opt in, put the line in an executable `pre-push` hook that does refuse the default branch. A minimal one:

```bash pre-push
#!/usr/bin/env bash
# guard: default-branch-push v1
# Git sends one line per ref: <local ref> <local sha> <remote ref> <remote sha>. The default branches are those of every
# remote, because a push may name a URL.
defaults="$(git for-each-ref --format='%(symref:lstrip=3)' 'refs/remotes/*/HEAD')"
while read -r _ _ ref _; do
  case " main master production ${defaults//$'\n'/ } " in
    *" ${ref#refs/heads/} "*) echo "guard: refused a push to ${ref#refs/heads/}" >&2; exit 1 ;;
  esac
done
exit 0
```

To cover every repo, save it as `~/.config/git/hooks/pre-push` and register it as a config hook:

```bash
git config --global hook.default-branch-push.event pre-push
git config --global hook.default-branch-push.command '~/.config/git/hooks/pre-push'
```

With an older git, put it in `.git/hooks/`, or in the folder that the global `core.hooksPath` names. A repo that sets its own `core.hooksPath` skips the global hook: have its `pre-push` run the shared one first, stop when that one fails, and carry the line `# guard-chain: default-branch-push v1`. The gate then checks that the shared hook holds the guard line. It looks in the folder that `repokit.chainedHooksPath` of the repo names when the hook or the repo uses that key, else in the global `core.hooksPath`. The line is a promise by the author of the hook: the gate checks that it is there, not what the hook does.

**Content directories.** `[gate] inert_dirs = ["research", "_meta"]` in a repo's committed kit config lists directories that hold notes or data. Text, data and image files there owe no proof of done; a script or a `.sql` file there still does. The list is read at the merge base, so a branch cannot add its own directory.

**Messages.** A refusal says what is missing and gives one `Fix:` command. `ship-gate.sh --json` prints the same refusal as one object, `{schema: "devkit.ship-gate/1", ok, code, message, missing, fix}`; rule codes appear only there.

`hooks/ship-gate.sh` refuses a `git push` or `gh pr create` while the branch spec's last review
verdict is `DO NOT SHIP`. `ship_rule_review_verdict` finds the spec the way the lane check does
(`spec-find.sh`), then reads every `## Review` section (an exact heading, so `## Review
disposition` does not count). The LAST `Verdict:` line there whose value starts with `SHIP`,
`FIX THEN SHIP` or `DO NOT SHIP` wins; `/kit:review` and `/kit:review-team` write it as
`### Verdict: ...` and replace the section on a re-run, so a fresh review clears the block.
Code fences (opened with 0 to 3 leading spaces, as in a list item) and other verdict words (`SOLID`, `SECURE`) are skipped. No section, no verdict or an
unreadable spec passes, and the other rules still apply. The spec is read as committed at the
pushed head, so an uncommitted edit does not clear a committed DO NOT SHIP.

A branch can edit its own verdict line, so the rule also cross-checks the run ledger. The review
commands (`/kit:review`, `/kit:review-team`, `/kit:battery`) record `review ran "<verdict> ..."`
after they write the spec, with the verdict (`SHIP`, `FIX THEN SHIP` or `DO NOT SHIP`) as the first
words of the reason. `gate-ledger.sh review-verdict <rid>` prints the LAST such verdict; a record
whose reason starts with anything else is skipped and never clears an earlier one. When that
verdict differs from the spec's last verdict, the push is refused with both verdicts named;
re-running the review records and writes the new one. A spec with no verdict at all is refused
only against a recorded `FIX THEN SHIP` or `DO NOT SHIP`: a recorded `SHIP` softens nothing. The
reason must start with the verdict followed by a space, `:`, `;`, `,`, `.` or the end, so
`SHIP-clean` is not a verdict.
A run with no recorded verdict is checked on the spec alone, as before. The ledger sits outside
the branch, so a commit cannot soften it, but any ledger writer can append a line: this check
raises the cost of a softened spec, it does not sign anything. The rule runs before the lane
checks, so it holds whatever the spec's `Lane:` says. It logs `BLOCKED | ship-gate | <slug>
(review verdict DO NOT SHIP)` or `(review verdict mismatch: spec '<v>', ledger '<v>')` to
`ship-gate.log`. Key: `[gate] review_verdict`, default ON, read
at the merge base (an opt-out must already sit on the default branch). Proof:
`tests/test-ship-gate-review-verdict.sh`, `tests/test-gate-ledger-amend.sh` (the reader).

### Amending a run's lane

A run owes one lane, resolved in one place (`lane_effective` in `lane-data.sh`, printed by
`gate ledger lane <rid> [--spec <path>] [--default]`): the LAST `START-AMEND`, else the FIRST
`START`, else the spec's `Lane:` header, else (only with `--default`) the classifier default.
ship-gate reads the lane through that verb. The lane the push is checked against is the STRICTER of
that ledger lane and the spec header (by lane rank), so a plain `START` cannot shed the header's
gates; only an amend written with `--lower --reason` may go below it. A `START` whose lane is not one of the lane names
(old ledgers carry `fix`, `light`, `standard`) reads as absent, so the next source answers; no
ledger is rewritten. A plain `start` with an unknown lane exits 64 and lists the valid names.

`gate ledger start --amend <rid> <lane> ...` appends a `START-AMEND` line; every reader, ship-gate
included, takes the LAST one as the run's lane. An amend may raise the lane. It refuses (exit 65,
nothing written) to lower it, because a lighter lane sheds required gates. Order: `tiny` < `small` <
`normal` = `bug` = `backfill` < `full`. The special lanes sit at `normal`'s rank, so moving
between them stays free and a drop from `full` to either needs the flags. An amend to any other
name (`tiny2`, `Tiny`) exits 64, because ship-gate reads the lane back as `[a-z-]+` and a look-alike
would read as `tiny`. To lower on purpose:

```
gate ledger start --amend --lower --reason "<why>" <rid> <lighter-lane> <classified> <type> ...
```

That first appends `GATE | lane-lower | override | <from> -> <to>: <reason>`, which lane
telemetry counts like any gate override, then the `START-AMEND`. `--lower` and `--reason` go
before the rid; `--lower` without a reason, or with a blank one, exits 64. `record-batch` amends
through the same path and has no such flags, so it cannot lower a run: run `start --amend --lower`
first. The ledger is append-only text, so a writer who bypasses
the verb can still append a raw line; the guard stops the sanctioned verb from doing it
silently. Proof: `tests/test-gate-ledger-amend.sh`.

### The hard-path floor and what it ignores

`ship_rule_floor` makes a diff that touches a hard path (migration, auth, secret, CI, infra or kit config: `kit.toml`, `.kit.toml`, or a root `repokit.toml`) owe a recorded `build` and `review`, whatever lane the spec names. Its proof is the proof-of-done rule's, which blocks the same merge and has its own switch. The other full-lane steps do not count here. It does not count a diff
that only changes documentation, or one whose changed lines in a non-doc file are blank lines
or `#` comments (`lane-classify.sh floor`). Anything it cannot decide keeps the floor: a
secret-pattern path, a symlink, a gitlink, an unknown file type, a mode change, a NUL byte, a
heredoc, triple-quote or YAML block file, a change next to a shebang or directive, a
scanner-suppression comment, or more than 50 hits or 8 seconds of scanning.

One `ci` hit is sized down by diff: a NEW file `.github/workflows/<name>.yml` (status added, mode 100644, name in `[A-Za-z0-9._-]`) whose whole text matches a closed line grammar, with no other path under `.github/` in the diff, and no workflow, job or job-name collision (an expression in a base name is a glob) with any workflow at the merge base, at `KIT_FLOOR_CONFIG_AT` and at the `origin/<default>` tip (no `origin/` default: the floor stands). The grammar admits a small plain check workflow and nothing else: `name:`, a block-style `on:` over `push`, `pull_request` and `workflow_dispatch` with only `branches:` and `paths:` lists, top-level `permissions: contents: read` (or `permissions: {}`), jobs holding `name:`, `runs-on:`, `timeout-minutes:` and `steps:`, and steps holding `name:`, `run:` (one plain line, or a `|` block), `uses: actions/checkout@<40-hex>` or `actions/setup-<name>@<40-hex>`, `with:`, `shell:` and `working-directory:`. Any other line, backslash, tab, CR, non-ASCII byte, `${{`, anchor, tag, flow collection or duplicate key keeps the floor. A base workflow with `workflow_run`, or with any line the reader cannot classify, keeps the floor. The floor verb prints `full tools-missing: <name>` when a tool it needs is absent and ignores `git replace` refs. A refusal costs one phase ledger. A sized diff still owes its proof; its phase ledger, the battery and the mega-merge floor drop. Each sized path (this rule and the comment-only rule) writes a `floor-sized` line that the hook shows as an `[advisory]` and logs as `SIZED | floor |`; the workflow line is never capped. The proof gate
sizes itself the same way: a diff made only of `*.md`/`*.txt`, `.kit.toml`, and documentation
or asset files under `docs/` classes `inert`. Source, build files and secret-shaped paths under
`docs/` keep their class. Proof: `tests/test-ceremony-fits-diff.sh`.

## Turning a gate on

The blocking quality gates are OPT-IN. The kit root says `false` for every key except
`board_row_gate`, `fixture_identities` and `review_verdict`, so a fresh install blocks nothing else until someone turns a gate on.
A repo whose committed `.kit.toml` sets `lane_gates = true` and `proof_of_done = true` enforces both from the first push, while a raw install keeps the kit root default.
Those three default on; a repo opts out with `<key> = false` in a committed
`.kit.toml`, under the same committed-and-clean rule as any project `false`. Two places do that, and both apply on
the next hook fire, no restart:

```toml
# machine-wide, every repo: ~/.config/devkit/kit.toml (the operator overlay)
# per repo: <repo>/.kit.toml, committed (adopt seeds this block with each key explained)
[gate]
proof_of_done      = true    # ship-gate: proof-of-done check (ADR-0025)
lane_gates         = true    # ship-gate: lane x phase required-gate check + no-Lane refusal (ADR-0024)
understanding_gate = true    # anti-rationalization Stop hook (ADR-0031)
commit_format      = true    # commit-subject lint
board_row_gate     = false   # board-row-gate hook: default ON, so the useful setting is false
fixture_identities  = false  # ship-gate fixture git identity check: default ON, so the useful setting is false
review_verdict     = false   # ship-gate DO NOT SHIP review verdict check: default ON, so the useful setting is false
```

`lib/gate/gate-policy.sh enabled <key> [root]` is the one reader; hooks call it and never
touch the config themselves (the "no hook reads kit.toml" lint in `tests/test-install-modules.sh`
stays load-bearing). A gate is on only when its key resolves to a literal `true` (project
`.kit.toml` > operator overlay > kit root). An unknown key is on, and only exit 1 from the
reader means off: a missing, truncated, or unreadable reader means on, so a broken kit never
drops a gate an operator turned on. Every skip leaves a line: `OFF-BY-CONFIG | <gate> | <slug>`
in `logs/ship-gate.log`, and an `OFF-BY-CONFIG` row in `anti-rationalization.log` /
`commit-format.log`. Advisories are not gates and keep printing. `safety-gate.sh` and
`secrets-guard.sh` have no key: they guard destructive git and credential leaks, not quality,
and are always on.

The trust model, stated plainly. The project file wins over the operator overlay on purpose:
a repo decides its own gates, so the overlay sets the machine default and a repo can go either
way (this is the one `[gate]` exception to the `kit_config_get_root` rule for PR-borne keys).
Turning a gate ON from the project file is never commit-gated. A project-level `false` over an
operator `true` applies only once `.kit.toml` is tracked and clean; an uncommitted or edited
copy leaves the gate on and prints a one-line hint, so an opt-out always rides inside a PR
where a review sees it. Pulling a branch that flips a key flips it for your own pushes on that
branch too. The proof classifier treats a `.kit.toml`-only diff as inert, whatever key it touches:
harness config owes no proof-of-done. A `kit.toml` diff is not inert and still owes proof. Proof: `tests/test-gate-opt-out.sh`, `tests/test-gate-opt-in.sh`.

## The merged check

`branch-merged.sh` is sourced, not a verb. `branch_merged [--need any|pr] [--tip SHA] [--prs-json FILE] [--numbers] <repo> <default> <gh state> <branch>` is the one answer to "has this branch reached the default branch". It prints one line, `SAFE ancestor|absorbed|squash|contained <phrase>`, `LEAVE tip <sha>`, `LEAVE base <name>`, `LEAVE none <phrase>`, `LEAVE fresh <phrase>` or `LEAVE nogh <note>`; callers branch on the first two words. Default rungs: ancestor of `origin/<default>`, absorbed content, a same-repo merged PR at the exact tip, and for a never-committed branch a `pull/<N>/head` review snapshot whose PR `gh api` shows merged into the default branch with the snapshot tip at or inside its head. `_branch_husk <repo> <default> <branch>` is the adjacent read: 0 only when a never-committed branch is a dead husk (readable reflog, tip on `origin/<default>`, no worktree holding it, no worktree HEAD reflog that moved away from it, newest reflog entry at least 60 minutes old). `--need pr` keeps only the PR rung (`wt.sh close`, the origin sweep, adopt, carry); a gh failure, a fork PR, a PR into another base or a tip past the PR head is always LEAVE. `wrap scan`, `apply`, `land`, `adopt`, `carry`, the origin sweep and `lib/goal/wt.sh close` call it. The checks that read one PR number the script just merged, the up-to-date direction (`is-ancestor origin/<default> HEAD`) and the `git cherry` and patch-id reads are different questions and carry `merged-ok: <reason>` markers; `tests/test-shared-lookups.sh` pins the list.

## Specs and decisions

| Where | What |
|---|---|
| `docs/decisions/0024-gate-ledger-and-ship-enforcement.md` | The lane gate + why mid-flight never blocks |
| `docs/decisions/0025-proof-of-done-ship-gate.md` | The proof gate |
| `docs/decisions/0026-colocated-table-first-proof.md` | Where a proof lives, and its shape |
| `docs/decisions/0031-understanding-gate.md` | The understanding-debt gate |
| `docs/decisions/0035-durable-ledger-root.md` | Where the ledger is written |
| `docs/specs/` | `SPEC-032` dispatch, `SPEC-042/044` proof-of-done, `SPEC-048` ship-gate fail-closed, `SPEC-071/077` ledger fixes, `SPEC-076` V-model descent, `SPEC-097` ledger durability, `SPEC-129` outcome-emit, `SPEC-130` coverage-delta, `SPEC-131` mutation-smoke, `SPEC-132/133` proof-table |

This module has no module-local `SPEC.md`; its specs are the numbered ones at the repo root.
That is why `lib/gate/SPEC` is still an open IOU in `tests/kit-contract-known-gaps.txt`.

## Tests

```bash
bash tests/test-gate-outcome.sh          # SPEC-129 outcome markers + the additive property
bash tests/test-gate-vocab-recording.sh  # every required gate name has a command that records it
bash tests/test-ledger-durability.sh     # SPEC-097 durable root, override guard, forgery
bash tests/test-ledger-substrate.sh      # the one append substrate
bash tests/test-front-door-advisory.sh   # front-door drift warns, clean diff / missing binary / no front_door skill stay silent, hook relays it in the systemMessage, a hanging binary is cut, a blocking gate still wins
bash tests/test-ship-gate-fail-closed.sh # SPEC-048
bash tests/test-ship-gate-bypasses.sh    # commands reviews used to move the default branch, and commit status writes that could become a merge; `open` ones wait for the follow-up
bash tests/test-ship-gate-bypasses-merge.sh # commands reviews used to skip the merge check
bash tests/test-ship-gate-feature-push.sh # a feature push is never stopped for proof or steps; a merge is
bash tests/test-ship-gate-proof-text.sh  # a proof in the branch description, a command, a PR; stale commit; no network
bash tests/test-ship-gate-refs-block.sh  # past bypasses: a push that could reach the default branch is refused
bash tests/test-ceremony-fits-diff.sh    # docs-only diffs class inert; comment-only edits skip the hard-path floor
bash tests/test-ship-gate-review-verdict.sh # DO NOT SHIP verdict blocks; last wins; ledger cross-check; key off
bash tests/test-gate-ledger-amend.sh        # start --amend raises freely, lowering needs --lower --reason; review-verdict reader
bash tests/test-gate-opt-out.sh          # [gate] false switches each quality gate off (machine has them on); safety gate immune
bash tests/test-gate-opt-in.sh           # kit defaults: every quality gate off; a project true turns one on
bash tests/test-ship-gate-profiles.sh    # install-dependent, see below
```

## The three things a newcomer gets wrong

**1. Recording a gate is not the same as passing it.** `check()` counts only a latest `ran` or
`override`. But `progress()` and `descent()` count a phase as *disposed* if it is anything other
than a bare skip, so a `skipped` entry **with a reason** shows up as a green tick in `progress`
and still fails `check`. A `rejected` phase counts as disposed too, but `progress` marks it `✗`. The checklist saying done does not mean the ship-gate agrees. That
divergence is deliberate (a skip is a decision worth seeing, not a pass), but it surprises
everyone once.

**2. The two gates fail in opposite directions.** (`hooks/ship-gate.sh` itself is a mix: its header lists where it closes and where it opens.) The lane gate **fails closed**: an unknown
lane is refused, because reading an empty required-list would vacuously pass and let a run ship
with zero gates enforced. The proof gate **fails open**: no repo, no base, empty diff, missing
tooling all return 0, because a gate bug must never block unrelated work. If you are adding a
check, decide which one you are, and say so.

**3. An override is not a skeleton key.** Two guards you will hit. A reason already used to
override a *different* gate in the same run is rejected (exit 65), because one reason pasted
across every gate defeats the audit trail. The one sanctioned bulk form is `override-all <rid> "<reason>" [--lane <lane>] [--kit-lanes] [--phases a,b]`: it writes one `via=all` row per missing required gate with the same reason, needs a reason of 10+ characters that is not a placeholder, refuses a `--phases` entry that is not missing, writes nothing on a refusal, and counts as a hand override on the dashboard. A hard-path floor refusal prints the exact call (`--lane full --kit-lanes --phases build,review`). And a proof-of-done override does **not** excuse
changed source files: it covers docs and sanctioned `deploy/` paths only. Overriding a branch
that touches `.sh`/`.py`/`.go` still blocks, by name.

Two smaller ones. `rid` is the branch slug with its leading `type/` segment stripped, and it must
stay byte-identical to `hooks/ship-gate.sh`'s `${BRANCH#*/}`; off a work branch it fails loudly
rather than record under a wrong key. The ship-gate profiles test runs the checkout hook with CLAUDE_PLUGIN_ROOT set to the repo root.
