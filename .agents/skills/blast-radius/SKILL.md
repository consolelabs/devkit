---
name: blast-radius
description: "Before changing shared code or wide renames"
disable-model-invocation: false
---

Applies to shared code, interfaces, config keys, wire formats and wide renames: find hidden readers, prove safety on the proof ladder, migrate with expand and contract. NOT for isolated single-file edits.

# Blast radius

## Scope and triggers

Use this skill before changing shared code, public interfaces, config keys, wire formats, schemas, or running a wide rename. Do not rely on a literal grep list or an unproven claim that a change is safe. For isolated single-file edits with no external callers, skip this skill.

Review policy and thresholds live in `policy/review-policy.toml` and `docs/standards/review.md`.

## Process

### 1. Find readers past grep

Grep catches literal symbol references only. Check every place a reader can hide:

- **Strings and templates:** dynamic lookups, format strings, SQL queries, shell `eval`, prompt text, and error-message matchers.
- **Config files:** TOML, YAML, JSON, `.env` keys, LaunchAgents, systemd units, and installer templates.
- **Docs and runbooks:** living docs, command instructions, worker specs, and copied templates.
- **Other repos:** downstream consumers, plugins, workers, dotfiles, and mirrored packages.
- **Wire formats:** HTTP/JSON payloads, DB columns, CLI flags, exit codes, and stdout parsers.
- **Jobs:** cron entries, CI workflows, automations, and scheduled scripts.

List each reader found, where it lives, and what breaks if the contract changes.

### 2. Prove the one safety fact

Name the single fact the change is safe because of (for example: "no caller passes a null value" or "the old key falls back to the new key"). Prove it by running real code, not by argument.

Classify your proof on the 5-rung ladder and always state where you stopped (`Stopped at: <rung>`):

| Rung | Meaning | Sufficient? |
|---|---|---|
| `said-so` | Asserted with no evidence | Never alone |
| `pointed-at-line` | Cited the real `file:line` or dependency source | Weak; shows intent only |
| `walked-the-case` | Traced the failure path step by step and showed it cannot reach | Static proof only |
| `ran-it` | Ran a test or script against the real code that fails loud if wrong | Minimum target |
| `reproduced-live` | Reproduced and verified in the running system | Strongest |

If you stop below `ran-it`, state what could not be run and why.

### 3. Renames and config keys: expand and contract

Never swap a live name or config key in one breaking jump. Move in three phases:

1. **Expand:** add the new name or key beside the old one. Keep both working.
2. **Migrate:** move readers to the new name and prove each one uses it (a ping, a log line, or a test).
3. **Contract:** remove the old name only after readers are proven on the new one.

For wide renames across many files:

- Put the rename in a **rename-only commit** with no behavior edits mixed in.
- Convert **1 target by hand** first.
- Script the rest, then **rerun the script on that 1 target** to prove parity and idempotence.
- Run readers' checks after the first target, then after all targets.
- Prefer structural tools over raw text replace: `ast-grep` (Tree-sitter AST patterns across 20+ languages), `Comby` (delimiter-aware matching across code and config), or `OpenRewrite` (type-resolved JVM/YAML/XML recipes).

### 4. Wide changes: cut by owner

- Split changes over `split_over_lines` in `policy/review-policy.toml` (and changes spanning multiple owners) along owner boundaries.
- Test and merge each owner slice on its own so each diff stays reviewable and rollback stays isolated.

## Red flags

- Calling grep output "all callers" without checking strings, config, docs, other repos, wire formats, and jobs.
- Stopping at `said-so` or `pointed-at-line` without saying why `ran-it` was skipped.
- Mixing a behavior edit into a rename-only commit.
- Deleting the old config key or wire field before proving readers moved to the new one.
- Running raw text replace where `ast-grep`, `Comby`, or `OpenRewrite` handles the structure cleanly.
- Landing a single PR over `split_over_lines` across unrelated owners.

## Credits

Adapted from `pstack` (`blast-radius` skill, Cursor plugins, Lauren Tan), Google's *Software Engineering at Google* Chapter 22 "Large-Scale Changes" (Hyrum Wright), and Martin Fowler's "Parallel Change" (expand and contract).
