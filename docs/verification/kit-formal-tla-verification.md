# Verification: kit-formal-tla

`/kit:verify` runs a repo's TLA+ models when `specs/tla/` exists, and `/kit:design` says when a design owes them. The runner is `lib/formal/tla.sh` (layout, config, exit codes: `lib/formal/README.md`). A repo without `specs/tla/` sees one `SKIP` row and exit 0.

## Why this graduated

The pattern ran first on a private CI runner-pool scheduler (5 TLA+ specs, `everystate` 0.4.1, no JVM). All clean configs pass in about 3 s over 3.4M states, all 20 BUG negative controls are refuted by exit code and exact property name, and 10 Go `conform` tests pass live and caught a real invariant gap in shipped code. The kit now carries the runner, so any repo with a high-risk state machine can do the same.

## Green run, fixture (fake and real everystate)

```
Command: bash tests/test-formal-tla.sh
Exit: 0
Output (excerpt):
  PASS no specs/tla: exit 0
  PASS pass: both controls are RED
  PASS pass: summary records timing and state counts
  PASS clean spec fails: exit 1
  PASS a control that passes: named as vacuous
  PASS a parse error is never a refutation: exit 1
  PASS missing everystate, no --require: exit 0 (skip)
  PASS missing everystate WITH --require: exit 2 (fails closed)
  PASS over budget: WARN, exit 0
  PASS conform_cmd false: exit 1
  PASS live: both controls RED on Bounded
  PASS live negative control: a clean spec with a real bug fails (exit 1)
  PASS negative control: a verify.md without the call is caught
  Results: 74 passed, 0 failed, 74 total
Verdict: PASS
```

Under `/bin/bash` 3.2 (macOS) the same 74 pass. Where `everystate` is not on PATH (CI) the 6 live cases are skipped and 68 of 68 run.

## Green run, a real adopter (private repo, names withheld)

The same runner, pointed at that adopter's `specs/tla/` with its real Go conformance tests as the conform command. The runner reads the layout the adopter already used, so the adopter changed nothing.

```
Command: bash lib/formal/tla.sh check --repo <adopter checkout> --budget 10 --conform-cmd 'go test -count=1 -run TLA ./internal/hub/... ./internal/linuxpool/... ./internal/capture/...'
Exit: 0
Output (excerpt, per-config rows elided):
  # everystate: everystate 0.4.1 - a TLA+ model checker (TLC-compatible command line) (validated on 0.4.1); spec dir specs/tla
  PASS	conform	go test -count=1 -run TLA ./internal/hub/... ./internal/linuxpool/... ./internal/capture/... (4.17s)
  SUMMARY	9 clean	21 controls	0 blocking	0 warnings	4.77s	states=4713966 distinct=1057816
Verdict: PASS
```

The 9 clean configs include two extra conform-sized configs; the 21 controls are its 20 BUG controls plus one recorded finding, which the runner runs as a control (`*_Finding.cfg`). A separate `go test -v -run TLA` shows 10 TLA tests passing (not skipped), each feeding `everystate conform` a real trace, and 3 more that feed a deliberately edited trace the model must refuse. The adopter checkout was only read.

## Negative controls

| Control | Result |
|---|---|
| clean spec fails (the invariant is violated) | exit 1, `FAIL Counter.cfg exit 12 (want 0)` |
| a BUG control unexpectedly passes (vacuous) | exit 1, `FAIL bugs/Counter_BugJump.cfg ... the control is vacuous or broken` |
| a BUG control hits a parse error (exit 150) | exit 1, never counted as a refutation |
| a BUG control refutes a different property | exit 1 |
| a control config that names no property | exit 1 |
| everystate missing, no `--require` | exit 0, `SKIP` and the install command |
| everystate missing, `--require` or `require = true` | exit 2 |
| conform command exits non-zero | exit 1 |
| `conform_cmd` from an uncommitted or locally edited config file | exit 1, never run; `--conform-cmd` runs it on purpose |
| compound or `$(` conform command | exit 2, never run |
| live everystate: the control config edited so it no longer fails | exit 1 |
| live everystate: the clean config edited to contain the bug | exit 1 |

The runner itself, mutated:

```
Command: bash tests/test-formal-tla.sh
Mutation: the refutation test in expect_red replaced by `[ "$CODE" -eq 0 ]` (any non-zero exit counts)
Exit: 1
Output:
  FAIL a parse error is never a refutation: exit 1 -- rc=0
  FAIL a refutation of a different property does not count: exit 1 -- rc=0
  Results: 71 passed, 3 failed, 74 total
Verdict: RED, as expected
```

A second mutation (the final blocking `exit 1` made unreachable) turns 17 assertions red (57 passed). Both restored byte for byte (`cmp`), then green again (74 passed).

## Other checks

```
Command: shellcheck -x -S warning lib/formal/tla.sh tests/test-formal-tla.sh
Exit: 0
Verdict: PASS
```

`bash -n` clean on both scripts. `bash tests/run-all.sh --changed` ran 49 suites with the new suite, `test-meta`, `test-kit-contract`, `test-no-personal-paths`, `test-count-claims`, `test-meta-docs-registry` and the registry freshness guard green.

## Not covered

- CI runs only the stubbed cases: the runners have no `everystate`. The real-tool cases run wherever it is installed.
- The conform step runs the command a repo names. A trace checker that accepts every trace would pass it; the repo's own tests must feed a trace the model forbids and require the refusal.
- Bounded model checking covers the configured bounds, not the whole system. A model is only as good as the promise it states: `/kit:design` Step 5d asks for the invariants to be named in the brief.
- Another `everystate` version than 0.4.1 warns and runs; its exit codes were not checked.
