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
