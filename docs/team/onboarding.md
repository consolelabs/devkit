# Onboarding

For a new contributor. This page gets you from a fresh clone to green local checks and your first PR.

## Prerequisites

The kit is bash and jq; one stats module also needs Python through `uv`.

| Tool | Why | Check |
|---|---|---|
| `git`, `bash`, `gh` | Branching, local harness checks and PR workflow | `bash scripts/doctor.sh` |
| `jq` | Every hook parses JSON with it | `jq --version` |
| `uv` | Python for `lib/stats/` (pinned in `lib/stats/.python-version`) | `uv --version` |

## First hour

Run the local check from the repo root on a fresh clone:

```sh
bash scripts/doctor.sh --fix
bash scripts/check.sh
```

Dev loop: `bash tests/run-all.sh` (diff-scoped suites plus the always-on lints, about 1 to 2 minutes). Structural checks: `bash tests/test-meta.sh`. The full command list is under "Commands (for dev on the kit)" in `CLAUDE.md`.

## Architecture map

Point new readers at `docs/SYSTEM-DESIGN.md` for the system overview and `docs/decisions/README.md` for past decisions.

| Component | Directory | What it does |
|---|---|---|
| Hooks | `hooks/` | Enforcement on Claude Code events |
| Slash commands | `commands/` | The `/kit:*` prompts |
| Subagents | `agents/` | Verifier and reviewer prompts |
| Modules | `lib/<subsystem>/` | Bash modules behind `bin/<subsystem> <verb>` |
| Skills | `.agents/skills/` | Portable `SKILL.md` playbooks |
| Tests | `tests/` | `test-<name>.sh` suites and `run-all.sh` |

## Before your first PR

1. Read `AGENTS.md` (the rules) and `docs/team/TEAM-WORKFLOW.md` (the reasons behind each rule).
2. Run `bash scripts/check.sh` before every push.
3. For any behavior change, add a proof file under `docs/verification/<slug>.md` (see `docs/verification/README.md`).
