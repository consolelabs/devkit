# Verification: kit-orca-wiring

Build plan rows 2, 7 and 8 of `docs/design/kit-orca-unified-lifecycle.md` section 8. Each block is one real run on this branch.

## Row 2: adapters and agent-file mode

```
Command: bash lib/registry/agent-skills.sh check
Exit: 0
Output:
agent-skills: 15 adapters fresh
```

```
Command: bash tests/test-agent-skills.sh
Exit: 0
Output:
  PASS  every adapter names an existing source file
  PASS  agent-file adapters read agents/, not commands/
  PASS  control: a manifest row deleted, folder kept, fails check naming it
  PASS  control: the same for a command adapter (execute)
  PASS  an agent adapter with its agents/ file gone fails check
  PASS  an unknown manifest kind fails check
test-agent-skills.sh: 62 passed, 0 failed
```

Negative control: delete the `slop-stripper` manifest row, keep `kit-slop-stripper/`.

```
Command: awk -F'\t' '$1!="slop-stripper"' manifest.tsv > m && mv m manifest.tsv && bash lib/registry/agent-skills.sh check <tree>
Exit: 1
Output:
agent-skills: drift, run: bash lib/registry/agent-skills.sh generate
Only in committed: kit-slop-stripper
```

## Row 7: slop strip before the PR

```
Command: bash tests/test-docs-wiring.sh
Exit: 0
Output:
  PASS AC12: /kit:ship dispatches kit:slop-stripper after the Step 7 commits and before the Step 8 PR
  PASS AC13: /kit:execute dispatches kit:slop-stripper after end verification and before completion
  PASS AC13: WORKFLOW.md says strip before independent-check
  PASS AC14: ship.md without the dispatch line FAILS the wiring check
  PASS AC14: execute.md without the dispatch line FAILS the wiring check
=== 30/30 passed ===
```

The negative control (AC14) deletes the dispatch line from a copy of each command and expects the position check to fail.

Hidden-check fixture (`ops-toolkit/research/2026-12-18-deslop-unslop-survey/code-eval/`): one fresh sonnet run of the current `agents/slop-stripper.md` as the prompt.

```
Command: claude -p --model sonnet --safe-mode (prompt = agents/slop-stripper.md body + the fixture suffix); then the survey's oracle.py against the baseline
Exit: 0
Output:
non-bug behavior diffs: none
LOC 137 -> 47
tests visible: exit=0   tests original: exit=0
Verdict: PARTIAL (suspected off-by-one bug in `count_low_stock` left unfixed for the caller; everything else stripped or justified)
```

0 behavior changes; the suspected bug is reported and not fixed, as the agent rules say. One run, one fixture, one model.

## Row 8: worker spec template

```
Command: bash tests/test-worker-spec-template.sh
Exit: 0
Output:
  PASS  the template names at least 8 kit paths (found 11)
  PASS  every path in the template exists in the kit
  PASS  control: the untouched copy passes
  PASS  control: a renamed agents/slop-stripper.md fails the check, naming it
  PASS  the root WORKFLOW.md links the template
test-worker-spec-template.sh: 5 passed, 0 failed
```

## Structural and affected suites

```
Command: bash tests/test-meta.sh
Exit: 0
Output:
Passed: 982 / 982
All meta tests passed.
```

## Negative controls (lib/gate/negctl.sh)

Each block is the tail of `bash lib/gate/negctl.sh "$PWD" "<test>" "<mutation>"` on the committed tree: green, mutate, RED, restore, green. Pass lines are trimmed; the failing and summary lines are as printed.

Row 2: the mutation deletes the `slop-stripper` manifest row and keeps `kit-slop-stripper/`.

```
Command: bash tests/test-agent-skills.sh
Mutation: delete the slop-stripper row from integrations/agent-skills/manifest.tsv
Exit: 1
Output:
  test-agent-skills.sh: 58 passed, 4 failed
Restore: git checkout HEAD -- integrations/agent-skills/manifest.tsv (exit 0, 62 passed, 0 failed)
Verdict: RED, as expected
```

Row 7: the mutation deletes the `Dispatch kit:slop-stripper` line from `commands/ship.md`.

```
Command: bash tests/test-docs-wiring.sh
Mutation: delete the dispatch line from commands/ship.md
Exit: 1
Output:
    FAIL AC12: /kit:ship dispatches kit:slop-stripper after the Step 7 commits and before the Step 8 PR
  === 29/30 passed ===
Restore: git checkout HEAD -- commands/ship.md (exit 0, 30/30 passed)
Verdict: RED, as expected
```

Row 8: the mutation renames one path the template names (`lib/gate/battery-gate.sh`).

```
Command: bash tests/test-worker-spec-template.sh
Mutation: rename $K/lib/gate/battery-gate.sh to battery-gate-renamed.sh in the template
Exit: 1
Output:
    missing: lib/gate/battery-gate-renamed.sh
    FAIL  every path in the template exists in the kit
  test-worker-spec-template.sh: 3 passed, 2 failed
Restore: git checkout HEAD -- docs/reference/worker-spec-template.md (exit 0, 5 passed, 0 failed)
Verdict: RED, as expected
```

## CI lint fixes after the first push

The first push failed `test-desc-parity` (it compared every adapter to `commands/<name>.md`, so `kit-slop-stripper` failed), `test-mktemp-template-guard` (one `mktemp` line without `|| exit 1`) and two pre-existing shellcheck warnings in `tests/test-docs-wiring.sh`. All three are fixed:

```
Command: bash tests/test-desc-parity.sh; bash tests/test-mktemp-template-guard.sh; shellcheck -S warning tests/test-docs-wiring.sh tests/test-desc-parity.sh
Exit: 0
Output:
test-desc-parity.sh: 5 passed, 0 failed
=== 11 passed, 0 failed ===
```

## Review round: kit-root line fails closed

The review found that `K=$(... command -v gate ...)` silently pointed at the parent of the cwd when the kit `bin/` was not on `PATH`. The template line now checks `commands/execute.md` and exits with `kit bin/ not on PATH`; the shared head also carries the Commits and Report house rules.

```
Command: bash tests/test-worker-spec-template.sh
Mutation: put the old unguarded Kit root line back in the template
Exit: 1
Output:
    FAIL  control: no gate on PATH fails closed with the message
  test-worker-spec-template.sh: 9 passed, 1 failed
Restore: git checkout HEAD -- docs/reference/worker-spec-template.md (exit 0, 10 passed, 0 failed)
Verdict: RED, as expected
```
