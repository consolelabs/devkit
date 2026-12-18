# Verification: host-guard-live-writers

The nightly regression on the Mini flagged `HOST STATE MUTATED` when live agents, not the suite, created `~/.local/state/devkit/logs/runs/<slug>.log` or appended a temp-path line to `logs/hooks/spec-drift-guard.log` (the hook logs the session's cwd). `tests/lib/host-state-guard.sh` could not tell those writers from a suite.

It now attributes by writer. `hsg_trace_begin` registers the guard pid in a marker dir (`/tmp/.devkit-host-guard.$UID`) and exports `KIT_WRITE_TRACE`. `ledger_append` and `kit_hook_log_dir` call `lib/telemetry/write-trace.sh`: a writer with the env logs to the suite trace; a writer without it that is not a descendant of the guard pid logs to a live trace; a descendant that lost the env (`env -i`) logs nowhere. A created file passes only when the live trace names it. A raw `echo`, python, `env -i`, an unset, wiped or moved trace all fail closed. CI and `KIT_HOST_STATE_GUARD_STRICT=1` stay strict.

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
[14] a live agent's writes pass: a run log it creates and a hook log line that names its own temp dir
  ok: a run log created by a live process: exit 0, silent
  ok: a hook line naming a temp dir, by a live process: exit 0
  ok: a suite that only resolves the hooks dir does not fail a live line without a temp path
[15] a suite write fails every way it can be made (probes A-H of the PR review)
  ok: A-raw-echo-runlog: exit 1, names the file
  ok: B-envi-ledger: exit 1, names the file
  ok: C-envi-hook-tmp: exit 1, names the file
  ok: D-unset-trace: exit 1, names the file
  ok: E-raw-hook-tmp: exit 1, names the file
  ok: F-python-runlog: exit 1, names the file
  ok: G-trace-wipe: exit 1, names the file
  ok: H-trace-rm: exit 1, names the file
  ok: suite-run-log: exit 1, names the file
  ok: suite-append: exit 1, names the file
  ok: suite-hook-plain: exit 1, names the file
  ok: a raw suite create fails while the live run log beside it passes
[16] CI and strict mode keep no tolerance, and a bare diff has no trace to excuse a create
[17] the marker dir: a finished guard leaves none, a dead guard's marker is dropped
[18] run-all: a live run log passes; a suite's ledger, raw and env-stripped writes fail by suite name
  ok: a live run log during the run: exit 0
  ok: leak shape 1: exit 1, names the file and test-leakyfixture
  ok: leak shape 2: exit 1, names the file and test-leakyfixture
  ok: leak shape 3: exit 1, names the file and test-leakyfixture
host-state-guard: 54 passed, 0 failed
Verdict: PASS
```

The reviewer's own probe script (cases A to H, adapted to this tree) gives rc=1 for all eight on this head.

## Negative control

Revert the guard and the two writers to the previous head (`git checkout bb72028d -- tests/lib/host-state-guard.sh lib/ledger/ledger.sh lib/telemetry/hook-log-dir.sh`), run the new test, restore.

```text
Command: bash tests/test-host-state-guard.sh   (guard and writers at bb72028d)
Exit: 1
Output:
  FAIL: resolve-only rc=1 out=HOST STATE MUTATED: suite-resolve-live-write changed the real kit state (1 entries)
  FAIL: A-raw-echo-runlog rc=0 out=
  FAIL: B-envi-ledger rc=0 out=
  FAIL: C-envi-hook-tmp rc=0 out=
  FAIL: D-unset-trace rc=0 out=
  FAIL: E-raw-hook-tmp rc=0 out=
  FAIL: F-python-runlog rc=0 out=
  FAIL: G-trace-wipe rc=0 out=
  FAIL: mixed rc=0 out=
  FAIL: stale marker kept
  FAIL: run-all leak 2 rc=0
  FAIL: run-all leak 3 rc=0
host-state-guard: 42 passed, 12 failed
Restore: git checkout HEAD -- tests/lib/host-state-guard.sh lib/ledger/ledger.sh lib/telemetry/hook-log-dir.sh
Exit: 0 (green after restore)
Verdict: PASS
```

On the earlier head a raw, python, `env -i`, unset-trace or wiped-trace write passed the guard, and a suite that only resolved the hooks dir failed a live line. Each is now closed.

## Other suites run

`test-hook-log-dir`, `test-ledger-substrate`, `test-ledger-durability`, `test-bash32-parse`, `test-pipefail-sigpipe-lint`, `test-locale-temp-env-lint`, `test-gate-ledger-usage`, `test-run-all-cache-schedule`, `test-adopt-heading`: all exit 0.

## Not covered

- A suite process that detaches from the run (a double fork, reparented to init) and drops the env looks like a live writer. Plain `env -i`, `setsid`, `timeout` and `nohup` children keep their parent chain and fail closed.
- Live writers on an install older than this change do not log to the live trace, so their new run logs fail the guard until that install updates. The Mini's ops-toolkit ignore list does not cover `logs/runs/`, by design.
- A suite that resolves the real hooks dir (running a hook un-isolated) and a live hook that writes a line naming a temp path in the same window fall back to the temp-path rule, so that live line can still fail. That suite already leaks isolation.
- Other files keep the temp-path rule.
