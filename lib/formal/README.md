# formal

`tla.sh` runs a repo's TLA+ state-machine checks with [everystate](https://github.com/mattzcarey/everystate), a Rust TLA+ model checker with no JVM. `/kit:verify` Step 6d calls it; `/kit:design` Step 5d says when a design should have these models.

## When a repo should have them

| Use it for | Skip it for |
|---|---|
| concurrent or distributed coordination (leases, CAS, retries, dedup) | trivial CRUD endpoints |
| resource packing and quotas | config plumbing |
| money, billing or ledger invariants | static docs |
| critical lifecycle or failover state machines | pure UI presentation |

A repo with no `specs/tla/` is untouched: `tla.sh` prints one `SKIP` line and exits 0.

## Layout it reads

```
specs/tla/
  Counter.tla                     the model: a pure decision rule, no I/O
  Counter.cfg                     a clean configuration: must pass
  Counter_Mac.cfg                 more clean configurations: <Spec>_<Focus>.cfg
  bugs/Counter_BugOverflow.cfg    a negative control: same spec, a Bug constant, ONE property to refute
  bugs/Counter_BugJump.cfg
  Counter_Finding.cfg             optional: a recorded finding, refuted on purpose
```

A config finds its spec by name: the exact `<name>.tla`, else the name before `_Bug` or `_Finding`, else the name before the first `_`. A control lists the property it refutes as its last `INVARIANT` or `PROPERTY` line.

## Use

```
bash lib/formal/tla.sh check [--repo DIR] [--spec-dir REL] [--require] [--budget SECS]
                             [--conform-cmd CMD | --no-conform] [--strict]
```

| Step | Passes when |
|---|---|
| 1. clean configs | every one exits 0; the total wall clock is reported against the budget (default 10 s), over it is a `WARN` |
| 2. negative controls | every one exits 12 (safety) or 13 (action property, liveness) **and** names the property its config lists (a liveness refutation is matched on its kind and exit code only, because everystate reports no property name for it). A control that passes, a parse or config error (150, 151) and a refutation of a different property all fail: the control is vacuous or broken |
| 3. conform | the repo's `conform_cmd` exits 0. The real code emits traces and `everystate conform` checks them against the model. No command set is a `SKIP` row, never a silent pass |

Fewer than 2 controls is a `WARN` (a model nobody tried to break is unproven).

Output is TSV `<status>\t<item>\t<detail>` (`PASS`, `RED` for a control refuted as wanted, `SKIP`, `WARN`, `FAIL`) and a `SUMMARY` row with the clean and control counts, blocking and warning counts, the clean-config seconds and the state counts. Exit:

| Code | Meaning |
|---|---|
| 0 | clean, skipped, or warnings only |
| 1 | a check failed (any `WARN` under `--strict`) |
| 2 | the check could not run: everystate missing under `--require`, a bad config or usage |

## Missing everystate

Without `everystate` on PATH it prints the install command and exits 0 with a `SKIP`. With `--require` (or `require = true`) it exits 2, so a repo that depends on the proof cannot pass without the tool. The kit installs nothing.

```
npm install -g everystate@0.4.1
cargo install everystate --version 0.4.1
```

0.4.1 is the version the models were validated on and the one the tests run against; another version warns and still runs. Set `everystate_version` to move that pin.

## Config

Read from `kit.toml` under `[dev.verify.tla]` or `[verify.tla]`, or `.kit.toml` under `[verify.tla]`, first match wins in that order; then the operator and kit-root files. A flag wins over every file.

```toml
[dev.verify.tla]
conform_cmd    = "go test -count=1 -run TLA ./..."
budget_seconds = "10"
require        = false
```

| Key | Meaning |
|---|---|
| `conform_cmd` | one simple command (no `;` `&` `\|` `<` `>` backtick `$(`), split on spaces and run directly with no shell, from the repo root. A compound one is exit 2. Put anything longer in a script: `bash scripts/conform.sh`. **Trust:** it runs code from this checkout, with the trust of the test suite `/kit:verify` already runs, so use it only on a branch you wrote or reviewed. From a repo config file it runs only when that file is tracked and unmodified (what runs is what the PR shows); otherwise it is a `FAIL`. `--conform-cmd` runs an uncommitted command on purpose |
| `budget_seconds` | wall-clock budget for the clean configs (default 10) |
| `require` | `true` fails (exit 2) when everystate is missing (default false) |
| `everystate_version` | the validated version (default 0.4.1) |

## Reference

The pattern was proven on a private CI runner-pool scheduler: 5 specs, 20 BUG controls and one recorded finding, about 3 s of model checking over 3.4M states, and Go tests that replay real scheduler traces through `everystate conform`. Tests: `tests/test-formal-tla.sh` (a fake everystate for the logic, the real one when installed). Proof: `docs/verification/kit-formal-tla-verification.md`.
