# User Journey

End-to-end journeys for the two people the kit serves: the operator (runs the kit day to day) and the developer (contributes to the kit or adopts a repo onto it). Each journey is one flow plus a table of what changes at each step. Command detail lives in [`../MANUAL.md`](../MANUAL.md); security surfaces live in [`../SECURITY-TRANSPARENCY.md`](../SECURITY-TRANSPARENCY.md).

## Journey 1: First-time install

Three supported entries; all land the same payload. Claude Code enforces the full hook roster; Codex, `agy` and Devin get the 12 hard guards plus the generated `kit-*` skill adapters in `~/.agents/skills/`.

```text
Entry A: Claude Code plugin          Entry B: standalone bash         Entry C: non-Claude runtimes
-------------------------------      ----------------------------     --------------------------------
claude plugin marketplace add   ->   bash install.sh [--with mods] -> bash install.sh, then register
consolelabs/devkit plugin            writes ~/.claude/devkit            the runtime hook manifest:
  then enable the kit plugin         + merges settings.json             codex-hooks.json / agy-hooks.json
                                     (atomic, timestamped backups)      / devin-hooks.json, plus owner-
                                     ~/.agents/skills/kit-* links       registered DEVKIT_ROOT, plus the
                                     generated for all runtimes         same kit-* skill links
```

| Step | What happens | What it touches |
|---|---|---|
| 1. Install | Copies the kit into `~/.claude/devkit/` (with backward-compatible `~/.claude/dwarves-kit` symlink, or plugin dir), writes `settings.json` entries atomically | `install.sh`, `hooks/hooks.json` |
| 2. Adapters | `lib/registry/agent-skills.sh` renders the 10 `kit-*` skill links into `~/.agents/skills/` | `integrations/agent-skills/` |
| 3. First session | SessionStart hook fires: anchor-root checks modules, context hooks inject board state and lane hints | `hooks/anchor-root.sh`, `hooks/session/` |
| 4. Verify | `bash tests/test-hooks.sh` in the kit repo; non-Claude runtimes run `lib/codex/approve.sh check` (Codex) or confirm the manifest registration | `tests/` |
| 5. Uninstall (opt out) | `bash install.sh --uninstall` removes the owned entries and leaves a note on any file it did not write | `install.sh` |

Pain points addressed: idempotent re-install (safe to run twice), no silent overwrite of existing `settings.json`, and a symmetric uninstall so the tool earns trust on day one.

## Journey 2: Adopting a new repository

Goal: a repo gets the operate contract and the hard-guard wiring without copying files by hand.

```text
/kit:adopt (or bash lib/adopt.sh) in the target repo
        |
        v
writes AGENTS.md pointer + CLAUDE.md loader   (skipped by adopt.agents_only)
writes WORKFLOW.md pointer + docs/verification/README.md proof marker
writes .kit.toml / kit.toml  ->  [repo] repokit settings + [dev.*] kit settings
        |
        v
repokit check passes natively  +  ship-gate sees the repo as adopted
        |
        v
operator flips opt-in modules in kit.toml as needed
```

| Decision | Default | Knob |
|---|---|---|
| Config layout | `kit.toml` at repo root; `[repo]` for repokit, `[dev.*]` for kit keys | `lib/config/kit-config.sh` reads layered: project > operator > root |
| AGENTS.md | Written as a pointer unless the repo already has one it wants to keep | `[adopt] agents_only = true` writes only the marker block |
| Re-apply | `adopt --refresh` rewrites the managed blocks after a kit update | `--with <module>` enables opt-ins at adopt time |
| Guard level | Safety-gate + ship-gate read `[gate]` and `[lane.*]` keys at merge base | `enabled <key> --at base` in `lib/config/gate-policy.sh` |

## Journey 3: Daily feature cycle

The normal lane: one unit of work from intake to merge, with the gate ledger recording every phase.

```text
/kit:start   ->  /kit:assign ID-NNN   ->  lane classification   ->  /kit:grill
   |                  |                        |                      |
   |              row claimed            lane-classify picks      type-shaped
   |              + goal draft           tiny | fast | normal       questions
   |                  |                   |  full (floor)          |
   v                  v                        v                      v
/kit:think  ->  /kit:spec (DRAFT -> VALIDATED, 7 reviewers)  ->  /kit:execute
                                                                 |
                                          builder -> verifiers --|  fix loop max 2
                                                                 v
/kit:review + lenses  ->  /kit:ship (ship-gate checks gates+proof, opens PR)
                          ->  /kit:wrap / kit-wrap (land, tidy, distill)
```

| Phase | Gate recorded | Who enforces |
|---|---|---|
| Intake | `start` (lane, type) + `grill` | `gate-ledger.sh`, logged at assign |
| Spec | `validate` round | 7 reviewers must APPROVE for VALIDATED |
| Build | `build` (+ fix-loop PARTIAL on max retries) | `/kit:execute` records; verifiers write the verification log |
| Review | `review` verdict | `review-team` + domain lenses |
| Ship | `ship` + proof check | `ship-gate` blocks push/`gh pr create` on gaps |
| Land | merge + row flip | `/kit:wrap`, `merge.command` via `scripts/pr-merge.sh` |

Honest edge cases the flow already handles: a `tiny` lane skips grill and the spec cycle; `fast` skips the validate round; a `stateful` proof class owes `deploy-proof` + UAT before ship (`proof-ledger check`).

## Journey 4: Parallel multi-worker / Orca wave flow

Several disjoint specs at once: each worker gets a worktree and a branch; the shared per-repo lock keeps writers off each other.

```text
wrap start <repo> <branch>   (per worker: worktree + claimed goal-registry entry)
        |
        v
worker builds on w*/<slug>   --shared flock serializes mutating verbs across workers--
        |
        v
wrap land   ->  push through ship-gate  ->  PR opened  ->  merge  ->  row shipped
        |
        v
wrap tidy / wrap sweep   (husk cleanup, review-snapshot GC, lock release)
```

| Mechanism | What it guarantees |
|---|---|
| `lib/wrap/wrap-common.sh` flock | One mutating `wrap` verb per repo at a time; re-entrant so a verb can call verbs; `WRAP_LOCK_WAIT_SECS` (default 120) bounds the wait |
| `dispatch-gate` | Touches-disjointness check before a wave is admitted; two workers never edit the same files |
| `goal-registry` | `claim/log/release` per worker so `dispatch` and humans see who owns what |
| husk/review-snapshot cleanup | `wrap sweep` removes stale worktree husks and review snapshots so parallel runs do not leak state |
| Activity log | `[wrap] activity_log` in `kit.toml` records land/merge events for audit |

## Where journeys break (and how they recover)

- **Hook blocks a legit command:** the block prints the rule code and fix; `docs/reference/hard-rules.tsv` lists every blocking rule. Never widen a hook to silence it; fix the command.
- **Ledger out of sync with reality:** `gate-ledger plan|progress` shows the road; `record ... override` exists but is a named, logged act.
- **Stale adapter links:** re-run `bash lib/registry/agent-skills.sh link` after a kit update; `agent-skills check` reports drift.
- **Unhappy runtime:** any runtime without a registered manifest degrades to advisory-only; the 12 hard guards need the manifest wired.
