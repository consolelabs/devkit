# Verification -- naming-aliases

Command, skill, and session-verb renames with backward-compatible aliases (`disable-model-invocation: true` stubs for `/kit:battery` -> `/kit:final-review`, `/kit:spec-validate` -> `/kit:spec-critique`, `kit:doc-drift` -> `kit:doc-audit`, `kit:repo-hygiene` -> `kit:repo-audit`, `kit:backlog-reconcile` -> `kit:backlog-audit`, plus `session usage` / `session observe` in `lib/session/session.sh`).

## Green run

```text
Command: bash tests/test-naming-aliases.sh
Exit: 0
Output:
Passed: 32 / 32
All naming-aliases tests passed.
Verdict: PASS
```

```text
Command: bash lib/registry/feature-registry.sh check
Exit: 0
Output:
feature-registry: docs/reference/FEATURES.md is fresh
Verdict: PASS
```

```text
Command: bash tests/test-listing-budget.sh
Exit: 0
Output:
commands: 38 entries, 9199 B
skills: 15 entries, 4779 B
agents: 32 entries, 8847 B
listing: 22825 B of 23500 B
ok - the kit tree is clean
ok - control: the untouched copy passes
ok - control: a 3,000-byte disable-model-invocation stub adds 0 bytes
ok - negative control: one 3,000-byte description fails (exit 1: listing budget exceeded by)
test-listing-budget.sh: 4 passed, 0 failed
Verdict: PASS
```

```text
Command: bash bin/test-affected --base origin/master
Exit: 0
Output:
test-affected: 113 selected, 113 pass, 0 cached, 0 fail, 0 timeout, 0 uncovered
Verdict: PASS
```

```text
Command: bash tests/test-agent-text-links.sh
Exit: 0
Output:
agent text: 94 docs, 385 refs checked
agent anchors/models: 98 docs, 7 anchors checked, 0 dead, 0 retired models
ok - the kit tree is clean
...
test-agent-text-links.sh: 6 passed, 0 failed
Verdict: PASS
```

```text
Command: claude -p --model haiku --plugin-dir "$PWD" (0-byte stub proof + live /kit:<old> invocations)
Exit: 0
Output:
Zero-byte proof (synthetic plugin probe):
P1 baseline: total_in=20087 (in=2, cc=0, cr=20085), sees_marker=false
P2 dmi=true (~12 KB descriptions): total_in=20087 (in=2, cc=0, cr=20085), sees_marker=false
Live branch plugin probe:
INIT slash_commands: ['kit:battery', 'kit:final-review', 'kit:spec-critique', 'kit:spec-validate', 'kit:backlog-audit', 'kit:backlog-reconcile', 'kit:doc-audit', 'kit:doc-drift', 'kit:repo-audit', 'kit:repo-hygiene']
MODEL sees in always-loaded listing: None
/kit:battery => points to /kit:final-review command, defined in commands/final-review.md
/kit:spec-validate => alias for /kit:spec-critique, instructions in commands/spec-critique.md
/kit:doc-drift => alias points to kit:doc-audit, defined in skills/doc-audit/SKILL.md
/kit:repo-hygiene => alias for kit:repo-audit, points to skills/repo-audit/SKILL.md
/kit:backlog-reconcile => alias for kit:backlog-audit, instructions at skills/backlog-audit/SKILL.md
Verdict: PASS
```

## Negative control

```text
Command: bash tests/test-naming-aliases.sh (NC assertions) && claude -p P3 dmi:false probe
Exit: 0 (negative controls refuse / fail as expected)
Output:
  PASS NC: bin/session bogus-verb refuses with exit 1
  PASS NC: stub without disable-model-invocation: true fails check
  PASS NC: stub pointing to missing target fails check
Synthetic claude -p P3 (disable-model-invocation: false): total_in=21530 (in=2, cc=6183, cr=15345), sees_marker=true
Model Skill-tool call against disable-model-invocation: true returns tool_use_error due to disable-model-invocation
Verdict: PASS
```

## Not proven
- Consumer repositories (`dotfiles`, `ops-toolkit`, `~/.orca/bots`) were not edited in this branch; remaining references are inventoried in the B4 handoff report for follow-up PRs (notably `dotfiles/home/dot_claude/skills/drift-reconcile/SKILL.md`, which calls the `Skill` tool on `kit:doc-drift` and `kit:backlog-reconcile`).
- In-repo files owned by open PR 1338 or excluded by B4 scope (`hooks/`, `lib/gate/`, `docs/WORKFLOW.md`, `lib/config/module-registry.md`, `lib/mega/mega-report.py`, `tests/test-gate-vocab-recording.sh`, `tests/test-every-step-review.sh`) were left untouched and still reference old command/skill names until PR 1338 merges.
