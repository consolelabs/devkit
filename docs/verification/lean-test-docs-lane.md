# Verification -- lean-test-docs-lane

`test.yml` gets a `changes` job. A PR whose files all sit on an inert path list (`docs/**/*.md`, root `*.md`, LICENSE, issue and PR templates) and whose diff names no suite in `bin/test-affected` skips `plan` and the test matrix. It runs `lint` plus one ubuntu job for the always-on lints. `test (summary)`, the required check, still reports.

## Green run
The `changes` filter step, extracted from the workflow and run in a scratch clone against nine diffs. Only the docs-only diff turns the lane on. The run uses the final step text (rename-safe diff, perl and header checks).

```
Command: bash filter.sh   # the `Detect a docs-only change` step, run with EVENT_NAME=pull_request BASE_SHA=<base> per diff
Exit: 0
Output:
A docs/retro/probe-note.md (docs-only, no suite named)     docs_only=true
B docs/MANUAL.md (15 suites name it)                  docs_only=false
C lib/<mod>/<file>.sh (code path)                          docs_only=false
D docs/retro/probe2.md + hooks/<file>.sh (mixed)           docs_only=false
E commands/design.md (prompt source, not inert)           docs_only=false
F push event, docs-only file                               docs_only=false
G git mv hooks/<file>.sh docs/retro/renamed.md (rename)    docs_only=false
H docs/retro/x.sh (non-doc file under docs/)               docs_only=false
I git rm docs/figures/debug.png (a suite checks figures)   docs_only=false
Verdict: PASS
```

The docs-only lane keeps a safety net. Its one ubuntu job runs the always-on lints:

```
Command: CI=1 bash tests/run-all.sh --changed <base> --time   # docs-only diff
Exit: 0
Output:
run-all: all 27 suites passed, 0 skipped for missing tooling
Verdict: PASS
```

Static check:

```
Command: actionlint .github/workflows/test.yml
Exit: 0
Output:
(no findings)
Verdict: PASS
```

## Negative control
Cases B to I are the negative control: the same filter on a code diff, a diff a suite reads, a mixed diff, a prompt-source diff and a non-PR event all leave `docs_only=false`, so the full lane runs. Without the `bin/test-affected` check, case B would flip to `true` and skip 15 suites that name `docs/MANUAL.md`.

```
Command: bash filter2-rename.sh   # same step without --no-renames, case G diff
Exit: 0
Output:
G git mv hooks/<file>.sh docs/retro/renamed.md             docs_only=true   (WRONG: the deleted hook is hidden)
Verdict: RED without --no-renames (with it: docs_only=false)
```

```
Command: bash filter2.sh   # previous step text that allowed images under docs/, case I diff
Exit: 0
Output:
I git rm docs/figures/debug.png                            docs_only=true   (WRONG: tests/test-doc-figures.sh would go red)
Verdict: RED with images allowed (final step: docs_only=false)
```

```
Command: bash filter-noguard.sh   # same step with the bin/test-affected check cut out, case B diff
Exit: 0
Output:
B docs/MANUAL.md, guard removed                            docs_only=true   (WRONG)
Verdict: RED without the guard (with it: docs_only=false)
```
