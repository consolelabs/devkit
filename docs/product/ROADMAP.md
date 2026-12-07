# Product Roadmap

Engineering milestones for `consolelabs/devkit` (the dwarves-kit workflow toolkit). Status is honest: `Shipped` means merged to `master`, `In progress` means a wave branch is open, `Planned` means specced and not started. Product direction lives in [`DIRECTION.md`](DIRECTION.md); work the kit defers on purpose lives in [`../reference/roadmap.md`](../reference/roadmap.md).

```text
v2.3.0 (baseline)              v2.4.0 program (waves)                          post-v2.4.0
-----------------------------   -------------------------------------------   ----------------------
Spec-driven lifecycle       ->  W1 cross-agent adapters + wrap hygiene   ->   10 more portable
hooks, lanes, gates,            W2 leak guard + gate hardening         ->   commands on demand
proof of done, wrap             W3 unified kit.toml + install + docs     ->   deeper multi-runtime
                                W4 gardener lints + 3x3 ablation       ->   parity
                                W5 SHA-bound ledger + AX contracts + release
```

## Scope decisions

- **Distribution stays bash + jq + git.** No daemons, no compiled binaries, no hosted service. A contributor reads every shipped script in under 30 seconds. This is the constraint behind every wave below.
- **One contract, four runtimes.** The operating layer (`AGENTS.md`, the lane matrix, the gate ledger) is tool-agnostic; Claude Code runs the full hook roster, Codex, Antigravity (`agy`) and Devin share the 12 hard guards through `hooks/anchor-root.sh --runtime`. New runtime work means extending the same contract, never a fork of it.
- **Gates enforce, advisors advise.** A gate either blocks with a named fix or stays advisory by design. Waves harden gates only where a real bypass was found in audit; no speculative enforcement.
- **Public repo, zero tenant leaks.** The repo is public, so operator paths, hostnames and internal tenant names are a release blocker, checked by `tests/test-no-personal-paths.sh` and the Wave 2 leak guard.
- **Explicit non-goals:** no hosted control plane, no per-repo daemon, no rewriting consumer workflow YAML, no Mermaid or binary assets in docs (ASCII diagrams only).

## Baseline: v2.3.0 (tagged 2026-10)

`v2.3.0` ships the spec-driven lifecycle (`/kit:think` -> `/kit:spec` -> `/kit:execute` -> `/kit:review` -> `/kit:ship` -> `/kit:retro`), the lane classifier with a hard-path floor, the gate ledger and proof-of-done gate, the `wrap` worktree/landing subsystem, the board and staging path, the execution planes (orchestrator, queue, dispatch, gauntlet), the audit loops, and the generated feature registry. Roughly two months of post-`v2.3.0` work sat in `CHANGELOG.md`'s `[Unreleased]` block; the `v2.4.0` program below lands it.

## Milestone v2.4.0: multi-runtime parity and hardened guards

Goal: make the same contract work identically across four agent runtimes, close every state-machine and security hole the Phase 0 audit found, and cut the release.

| Wave | Scope | Status | Lands |
|---|---|---|---|
| Wave 1 | Cross-agent `kit-*` adapters + `wrap` hygiene | Shipped | 10 thin generated adapters (`integrations/agent-skills/kit-*`, `lib/registry/agent-skills.sh`) linked into `~/.agents/skills/` for `agy`, Codex and Devin; shared re-entrant per-repo `flock` on every mutating `wrap` verb; trailing-`--pr` parser fix, `sha1` writer-mark keys, idempotent archive-retry (#1280, #1281) |
| Wave 2 | Public-repo leak guard + gate/guard hardening + hook fast-path | Shipped | `proof-ledger` reads committed-tree only (`$base..$PHEAD`); `ship-gate` checks `$PHEAD`, drops the `--force` bypass, gains a `case` fast-path; `lane-classify` evaluates `--files` before `tiny` and `floor` fails closed; `repokit#52/#30/#1279` guard parity in `scripts/`; `no-tenant-leak` gate + negative control (#1282) |
| Wave 3 | Unified `kit.toml` self-adoption + `install.sh` hardening + product/arch docs | In progress | Shipped defaults move to `defaults/kit.toml`; repo-root `kit.toml` unifies `[repo]` (Repokit) + `[dev.*]` (kit) so `repokit check` passes natively; atomic `settings.json` writes and symmetric owned `--uninstall`; `docs/product/ROADMAP.md`, `USER-JOURNEY.md`, `SECURITY-TRANSPARENCY.md`, `SYSTEM-DESIGN.md` Rev F + verified 2x UML PNGs |
| Wave 4 | Samwise gardener lints + blinded 3x3 ablation | Planned | 6 deterministic gardener lints over the ~1 MB command/agent/skill payload, then a pre-registered blinded 3x3 command-body ablation (blinded grading rubric, hard pass/fail promotion thresholds, negative controls) before any prose prune lands |
| Wave 5 | SHA-bound ledger + AX contracts + release | Planned | Gate and proof-override records bound to commit SHA/base+head range; unified `--json` envelope (`devkit.<subsys>.<verb>/1`) and standardized exit codes (`0/1/2/3/4/64/65/66`) across `wrap`, `gate`, `classify` and `install.sh`; `v2.4.0` tag + GitHub Release + `[Unreleased]` archived |

Wave exit criteria are mechanical: every wave branch passes `bash scripts/check.sh`, `bash tests/run-all.sh --changed`, and the shipped negative controls for its invariants (`I-W*`, `I-G*`, `I-C*`, `I-*` in `docs/SYSTEM-DESIGN.md` Rev F).

## Post-v2.4.0 horizon

| Item | Trigger | Shape |
|---|---|---|
| 10 additional portable commands | On demand, when a non-Claude runtime asks for a command the 10 lifecycle adapters do not cover | Extend `integrations/agent-skills/` and `manifest.tsv`; same thin-adapter pattern, no new contract |
| Deeper multi-runtime parity | Real demand from Cursor, Gemini or OpenCode users, or Codex beyond the hard controls | Native loaders for commands, agents and skills per runtime; deferred deliberately in `docs/reference/roadmap.md` |
| Test-suite speed + `mktemp` hardening | After v2.4.0 | Split the slowest suites, bound `tests/run-all.timings` reads, add `EXIT` trap cleanup to unguarded `mktemp` sites (audit leftovers) |

## How this roadmap stays honest

- A row moves to `Shipped` only when its PR merges; the feature registry (`docs/reference/FEATURES.md`) lists what is real today and `bash lib/registry/feature-registry.sh check` keeps it fresh.
- Dated records (specs, proofs, retros) carry their own dates; this file tracks program state, not a calendar.
