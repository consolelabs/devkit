# Verification: host-guard-live-writers

The nightly regression on the Mini flagged `HOST STATE MUTATED` when live agents, not the suite, created `~/.local/state/devkit/logs/runs/<slug>.log` or appended a temp-path line to `logs/hooks/spec-drift-guard.log` (the hook logs the session's cwd). `tests/lib/host-state-guard.sh` could not tell those writers from a suite. It now attributes by writer: the guard exports `KIT_WRITE_TRACE`, `ledger_append` and `kit_hook_log_dir` append the path they write to it, and only the suite's process tree inherits that env. CI and `KIT_HOST_STATE_GUARD_STRICT=1` stay strict.

Surface: headless shell test harness, no visible UI surface.

## Reproduction on master

```text
Command: HOME=<scratch> bash tests/lib/host-state-guard.sh run stub -- bash -c '(sleep 0.3; echo "... | START | repo=live-agent" > "$HOME/.local/state/devkit/logs/runs/live-agent.log") & sleep 1; wait'
Exit: 1
Output:
HOST STATE MUTATED: stub changed the real kit state (1 entries)
  CREATED	<scratch>/.local/state/devkit/logs/runs/live-agent.log
Verdict: PASS (the bug reproduces on master)
```

## Green run

```text
Command: bash tests/test-host-state-guard.sh
Exit: 0
Output:
[14] a live agent's run log is not a suite write; a suite write to the same dir still fails
  ok: a run log created by a live process while the suite runs: exit 0, silent
  ok: a run log created by the suite: exit 1, names the file
  ok: a nested suite process appending to an existing run log: exit 1 (no temp path needed)
  ok: creates outside runs/*.log still fail
  ok: CI set: a live run log fails
  ok: KIT_HOST_STATE_GUARD_STRICT=1: a live run log fails
  ok: no trace: a created run log fails closed
[15] run-all: a live run log passes, a suite's ledger write to the same dir fails by suite name
  ok: a live run log during the run: exit 0
  ok: a suite's ledger write: exit 1, names the file and test-leakyfixture
[16] a live session's hook log line that names its own temp dir is not a suite write; a hook run by the suite still fails
  ok: a live hook appends a temp-path line during the run: exit 0
  ok: the suite's own hook run: exit 1, names the log
  ok: a suite hook line with no temp path still fails
host-state-guard: 42 passed, 0 failed
Verdict: PASS
```

## Negative control

Revert the three source files to master (`git checkout origin/master -- tests/lib/host-state-guard.sh lib/ledger/ledger.sh lib/telemetry/hook-log-dir.sh`), run the new test, restore.

```text
Command: bash tests/test-host-state-guard.sh   (sources reverted to master)
Exit: 1
Output:
  FAIL: live run log rc=1 out=HOST STATE MUTATED: live-run-log changed the real kit state (1 entries)
  FAIL: suite append rc=0 out=
  FAIL: run-all leak rc=0 ...
  FAIL: live hook rc=1 out=HOST STATE MUTATED: live-hook changed the real kit state (1 entries)
  FAIL: suite hook plain rc=0 out=
host-state-guard: 36 passed, 6 failed
Restore: git checkout HEAD -- tests/lib/host-state-guard.sh lib/ledger/ledger.sh lib/telemetry/hook-log-dir.sh
Exit: 0 (green after restore)
Verdict: PASS
```

The `live` cases show the bug: a live writer trips the guard. The `suite` cases show the new strictness: a suite's append that names no temp path used to pass.

## Other suites run

`test-hook-log-dir`, `test-ledger-substrate`, `test-ledger-durability`, `test-bash32-parse`, `test-pipefail-sigpipe-lint`, `test-locale-temp-env-lint`, `test-gate-ledger-usage`, `test-run-all-cache-schedule`, `test-adopt-heading`: all exit 0.

## Not covered

A write that bypasses `ledger_append` and `kit_hook_log_dir` is not attributed to the suite: a new `runs/*.log` made by a raw `echo >` passes, and a raw append to a hook log passes. Every kit writer uses one of the two; other files keep the temp-path rule.
