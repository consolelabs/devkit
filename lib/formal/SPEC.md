# formal module contract

`tla.sh` is the check `/kit:verify` Step 6d runs for a repo that keeps TLA+ models under `specs/tla/`. `/kit:design` Step 5d says when a design owes those models. This file pins the invariants a change to `tla.sh` must not break.

## Surface

```
tla.sh check [--repo DIR] [--spec-dir REL] [--require] [--budget SECS]
             [--conform-cmd CMD | --no-conform] [--strict]
```

TSV rows `<status>\t<item>\t<detail>` (`PASS`, `RED`, `SKIP`, `WARN`, `FAIL`) and a `SUMMARY` row. Exit 0 clean, skipped or warnings only; 1 a check failed; 2 it could not run or bad usage. Layout, config keys and trust notes: `README.md`.

## Tests

`bash tests/test-formal-tla.sh` (root-level, named for the module so `tests/test-kit-contract.sh` C4 resolves it). A fake `everystate` carries the logic cases; a real one, when on PATH, runs the same fixture.

## Invariants

| # | Invariant | Enforced by |
|---|---|---|
| 1 | A repo with no `specs/tla/` gets one `SKIP` row and exit 0, even under `--require` | the no-specs cases |
| 2 | A BUG control counts only when its exit code (12 or 13) and the violated property name both match the config; a control that passes, a parse error (150) and a refutation of another property are FAILs | the negative-control cases, the mutation in `docs/proof-of-done.md` |
| 3 | A failing clean config, a config with no `.tla`, a failing conform command and a missing clean config all exit 1 | the negative-control and conform cases |
| 4 | A missing `everystate` skips with exit 0, and fails with exit 2 under `--require` or `require = true` | the missing-tool cases |
| 5 | `conform_cmd` is one simple command, run with no shell from the repo root; a compound one is exit 2 and never runs. From a repo config file it runs only when that file is tracked and unmodified, else a FAIL; `--conform-cmd` is the explicit override | the conform cases |
| 6 | A blocking row exits 1 and a `WARN` exits 0, except under `--strict` | the budget and control-count cases |
| 7 | It reads the repo and writes nothing in it (temp files live in a `mktemp` dir removed on exit) | no write path in `tla.sh` |

## Not covered

The models themselves: `tla.sh` proves a model passes, that its controls can fail, and that real traces conform. Whether the model captures the right promise is a design review question (`/kit:design` Step 5d).
