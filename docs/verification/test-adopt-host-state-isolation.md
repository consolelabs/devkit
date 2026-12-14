# Verification: test-adopt-host-state-isolation

Tests that ran `lib/adopt.sh` or `install.sh` could write under the real `${XDG_STATE_HOME:-$HOME/.local/state}/{devkit,dwarves-kit}` of the machine running them (`lib/adopt.sh` and `install.sh` both run `lib/telemetry/kit-migrate.sh`). This change isolates HOME and the XDG dirs in every suite that leaked, and adds `tests/lib/host-state-guard.sh`, which `tests/run-all.sh` runs around the suites. The guard fails the run, naming the suites that were running, when anything under the real kit state dirs is created, removed, or changed by test-shaped writes.

Surface: headless shell test harness, no visible UI surface.

## What leaked, found by sweep

Method: every one of the 414 suites ran in its own synthetic "real host" (a throwaway HOME seeded with `.local/state/dwarves-kit/logs/hooks/ship-gate.log` and `.claude/dwarves-kit/state/s`), in two shapes: `unset` (run-all's shape: HOME real, XDG unset) and `xdg` (a developer who exports `XDG_STATE_HOME`). The guard diffed the fake host after each suite. Two suites (`test-wrap-land`, `test-wrap`) hit the sweep's 600s ceiling under load with 0 mutations; `test-hooks` was not run in `xdg` shape.

| Suite | Shape | Written before the fix | After the fix |
|---|---|---|---|
| test-adopt | xdg | `logs/.migrated`, `logs/hooks/.migrated` | 0 |
| test-install-contract | unset | same two sentinels | 0 |
| test-install-modules | unset | `devkit/harvest/last-ledger` | 0 |
| test-no-personal-paths | unset | same two sentinels | 0 |
| test-kit-foldin-hooks | unset | `logs/hooks/citation-guard.log` | 0 |
| test-wave5-ax-ledger | unset | `logs/completeness.log` | 0 |
| test-harness-dispatch | unset | `logs/runs/e2e.log` | 0 |
| test-mega-merge | unset | `logs/mega-merge.log` | 0 |
| test-multiplexer | unset | `logs/runs/sg-01.log`, `sg-02.log` | 0 |
| test-orchestrate | unset | `logs/runs/noclaim-retry.log` | 0 |
| test-orchestrate-serial-join | unset | five `logs/runs/node-*.log` | 0 |
| test-orchestrate-tiered | unset | `logs/mega-merge.log` | 0 |
| test-proof-override-order | unset | `logs/proof-overrides.log` | 0 |
| test-spec-states | unset | `logs/hooks/spec-drift-guard.log` | 0 |
| test-agent-skills, test-install-clis, test-install-mods, test-install-plugin-detect, test-meta-contract, test-meta-plugin-hooks, test-skills-root | xdg | the two sentinels | 0 |
| test-board-sweep, test-board-sweep-expire, test-board-sweep-mirror | xdg | `devkit/backlog-sync/health-state.json` | 0 |
| test-adopt-heading | both | nothing (its `CLAUDE_DIR` fixture short-circuits kit-migrate) | 0, isolated anyway |

The first real-host `tests/run-all.sh --changed` run, before the fixes, tripped the guard on the developer machine: `runs/sg-01.log`, `runs/sg-02.log`, `mega-merge.log`, `completeness.log` and `proof-overrides.log` were modified by suites. Earlier runs had already appended `vf-gate-override-order` rows to the real `proof-overrides.log` (test-proof-override-order). Those rows are harmless test residue and were not removed.

Fix shape:
- Suites with their own temp dir get `HOME`, `XDG_STATE_HOME`, `XDG_CACHE_HOME`, `XDG_CONFIG_HOME` pointed at a throwaway home, removed on EXIT (test-adopt, test-adopt-heading, test-install-contract, test-install-modules, test-no-personal-paths, test-kit-foldin-hooks, test-wave5-ax-ledger, and the eight orchestrate, multiplexer, mega-merge, harness-dispatch, proof-override-order and spec-states suites).
- Suites that already set a per-case HOME only lose the exported `XDG_STATE_HOME` that overrode it (`unset XDG_STATE_HOME XDG_CACHE_HOME XDG_CONFIG_HOME`), the same thing run-all does for every suite.

## Negative control: unpatched vs patched, synthetic fake HOME

Re-run after merging master (which moved the default state root from `dwarves-kit/logs` to `devkit/logs` and migrates the legacy dir). The unpatched suite now leaks into `devkit/logs`, including the copied legacy `ship-gate.log`.

The unpatched files are `git show origin/master:tests/test-adopt.sh` and `origin/master:tests/test-adopt-heading.sh`, copied next to the patched ones and run through the guard with `HOME` and `XDG_STATE_HOME` pointing at a seeded fake host. The real `~/.local/state` is never read or written by these runs.

```text
Command: HOME=<FAKE_HOME> XDG_STATE_HOME=<FAKE_HOME>/.local/state bash tests/lib/host-state-guard.sh run unpatched-test-adopt -- bash tests/zz-unpatched-test-adopt.sh
Exit: 1
Output:
PASS=100 FAIL=0
HOST STATE MUTATED: unpatched-test-adopt changed the real kit state (7 entries)
  CREATED	<FAKE_HOME>/.local/state/devkit	-
  CREATED	<FAKE_HOME>/.local/state/devkit/logs	-
  CREATED	<FAKE_HOME>/.local/state/devkit/logs/.migrated	1797202898
  CREATED	<FAKE_HOME>/.local/state/devkit/logs/.state-migrated	1797202898
  CREATED	<FAKE_HOME>/.local/state/devkit/logs/hooks	-
  CREATED	<FAKE_HOME>/.local/state/devkit/logs/hooks/.migrated	1797202898
  CREATED	<FAKE_HOME>/.local/state/devkit/logs/hooks/ship-gate.log	1797202898
Verdict: RED, as expected (the guard catches the exact leak: the suite's own assertions are green, the guard is red)
```

```text
Command: HOME=<FAKE_HOME> XDG_STATE_HOME=<FAKE_HOME>/.local/state bash tests/lib/host-state-guard.sh run unpatched-test-adopt-heading -- bash tests/zz-unpatched-test-adopt-heading.sh
Exit: 0
Output:
ok - fresh adopt uses devkit
ok - legacy refresh replaces one heading in place
ok - devkit refresh is byte-identical
Verdict: PASS (honest result: the unpatched heading test did not leak, its CLAUDE_DIR fixture makes kit-migrate return early; it is isolated as hardening)
```

```text
Command: HOME=<FAKE_HOME> XDG_STATE_HOME=<FAKE_HOME>/.local/state bash tests/lib/host-state-guard.sh run patched-test-adopt -- bash tests/test-adopt.sh
Exit: 0
Output:
PASS=100 FAIL=0
Verdict: PASS (0 host-state mutations)
```

```text
Command: HOME=<FAKE_HOME> XDG_STATE_HOME=<FAKE_HOME>/.local/state bash tests/lib/host-state-guard.sh run patched-test-adopt-heading -- bash tests/test-adopt-heading.sh
Exit: 0
Output:
ok - fresh adopt uses devkit
ok - legacy refresh replaces one heading in place
ok - devkit refresh is byte-identical
Verdict: PASS (0 host-state mutations)
```

The unpatched `test-adopt.sh` leaks only when `XDG_STATE_HOME` is exported: its install.sh cases set `HOME` per case, so with XDG unset (run-all's shape) they stay inside the temp home. With `HOME=<FAKE_HOME>` and XDG unset the unpatched suite showed 0 mutations in the same sweep.

The same negative control is pinned in `tests/test-host-state-guard.sh` case 9 (an adopt run whose `CLAUDE_DIR` is the host's own `~/.claude`, the shape a developer machine has) and case 10 (a leaky fixture suite inside a fixture `run-all.sh`).

## Green runs

```text
Command: bash tests/test-host-state-guard.sh
Exit: 0
Output:
[9] negative control: an adopt suite on the real host state is caught; the isolated one passes
  ok: unisolated adopt: exit 1, the kit-migrate sentinels are named
  ok: isolated adopt: exit 0, 0 host-state mutations
[10] run-all.sh sources the guard and fails the run on a mutation
  ok: run-all exits 1 and names test-leakyfixture, not test-cleanfixture
  ok: the clean fixture alone passes
  ok: KIT_HOST_STATE_GUARD=off skips the guard

host-state-guard: 30 passed, 0 failed
Verdict: PASS
```

```text
Command: bash tests/test-adopt.sh
Exit: 0
Output:
ok - in-place plugin cache install leaves project settings.json alone without warning
---
PASS=100 FAIL=0
Verdict: PASS
```

```text
Command: bash tests/test-adopt-heading.sh
Exit: 0
Output:
ok - fresh adopt uses devkit
ok - legacy refresh replaces one heading in place
ok - devkit refresh is byte-identical
Verdict: PASS
```

Final fake-HOME recheck of every changed suite in both shapes (each its own fake host):

```text
Command: for m in unset xdg; do <sweep-one> tests/test-<suite>.sh $m; done   (25 suites)
Exit: 0
Output:
unset tests/test-adopt.sh rc=0 mutations=0
xdg tests/test-adopt.sh rc=0 mutations=0
... 48 more lines, every one rc=0 mutations=0
Verdict: PASS
```

```text
Command: KIT_TEST_LOCK=0 bash tests/run-all.sh --changed --time
Exit: 0
Output:
run-all: --changed against d66cffea: 29 changed files -> 66 suites (46 named, the rest always-on)
run-all: 66 suites, 4 at a time, 0 serial
..................................................................
run-all: all 66 suites passed, 0 skipped for missing tooling
Verdict: PASS (real host, real HOME: 0 host-state mutations, every suite green)
```

`KIT_TEST_LOCK=0` only skips the host test lock, which another session's `run-all --all` held for the whole task.

```text
Command: bash scripts/check-features-sync.sh
Exit: 0
Output:
feature-registry: docs/reference/FEATURES.md is fresh
Verdict: PASS
```

```text
Command: bash -c 'mapfile -t F < <(git diff --name-only origin/master -- "*.sh"); shellcheck -x -S warning "${F[@]}"'
Exit: 0
Output:
(no output: every changed shell file is clean at -S warning)
Verdict: PASS
```

```text
Command: bash tests/test-mktemp-template-guard.sh
Exit: 0
Output:
=== 11 passed, 0 failed ===
Verdict: PASS (11 passed, 0 failed)
```

## Review blockers: RED against 76265e36, green after

Independent review found two false negatives in `tests/lib/host-state-guard.sh`, and CI found one test bug. Each has a regression case in `tests/test-host-state-guard.sh`. The cases were first run against the helper at commit 76265e36 and failed there.

```text
Command: env -u CI bash tests/test-host-state-guard.sh    (new cases 11 to 13 against the helper at 76265e36)
Exit: 1
Output:
  FAIL: large append rc=0 out=
  FAIL: custom TMPDIR rc=0 out=
  FAIL: spaced HOME rc=0 out=
  FAIL: spaced XDG rc=0 out=
host-state-guard: 26 passed, 4 failed
Verdict: RED, as expected (each case is a leak the old helper let through)
```

- Blocker 1a: a 200KB append whose first line names `/tmp/` made `grep -q` exit early, `tail` died of SIGPIPE, `pipefail` returned 141 and `!` turned that into "live write". The match now drains its input (`grep -aF ... >/dev/null`) and reads `PIPESTATUS`, and a failed `tail` is never waved through.
- Blocker 1b: `[$]TMPDIR` matched the literal text. The expanded `${TMPDIR}` is now one of the fixed-string patterns (only when non-empty).
- Blocker 2: `for base in $(_hsg_bases)` split a HOME or `XDG_STATE_HOME` with spaces, so no dir was watched. It is now `while IFS= read -r base ... done < <(_hsg_bases)`. The size lookups pass the path through `ENVIRON`, not `awk -v`, so a backslash in a path is not an escape.
- CI, ubuntu: case 8 compared two trees with `stat -f`, which on GNU `stat` means "filesystem status" and prints free-block counts that drift. It now probes `stat -c` first. The suite is green under both `CI=true` and `env -u CI`.
- CI, locale lint: both `LC_ALL=C sort` calls are now `env LC_ALL=C sort`.
- CI, shellcheck: `test-board-sweep-mirror.sh` (`ls | grep`, unused `fail`), `test-install-plugin-detect.sh` (`cd` without `|| exit`) and 27 older warnings in `test-mega-merge.sh` are fixed, so every changed shell file is clean.

## CI flake: test-job-count on ubuntu shard 1/5

CI on head 87a7c700 failed `test-job-count` once: `lib/session/observe/tests/smoke.sh disturbed the repo: written: .git/index`. The run listed no changed file, no git write and no tree change, and `smoke.sh` runs no git at all. Cause: the test judged the index by the mtime of `.git/index`, and git rewrites that file on any read-only call (including the final `git status` of the test's own `fingerprint`) when it settles racily clean entries or refreshes the stat cache. Nothing in this PR touches the live repo; the check was timing-dependent on the checkout. `touched()` now judges the index by what it holds (`ls-files -s` checksum and `status` in the fingerprint) and by the git calls that write it, not by the file's mtime.

```text
Command: bash <copy of tests/test-job-count.sh with the old touched()> (new case: a no-op suite on a freshly written repo), run 3 times
Exit: 1
Output:
NOT ok - a stat-cache refresh was reported as a disturbance: written: <TMP>/racy-repo/.git/index
PASS=10 FAIL=1
Verdict: RED, as expected (the old check reproduces the CI failure on a suite that does nothing, 3 of 3 runs)
```

```text
Command: bash tests/test-job-count.sh    (3 runs)
Exit: 0
Output:
PASS=11 FAIL=0
Verdict: PASS
```

A second new case stages a file with the real git binary, past the call shim, and still fails the suite through `tree changed`, so the check lost no coverage of real index writes.

## Design notes

- Watched paths: `<base>/devkit` and `<base>/dwarves-kit` for `base` in `$XDG_STATE_HOME` (when set) and `$HOME/.local/state`. run-all unsets `XDG_STATE_HOME` for every suite, so a suite then writes to `$HOME/.local/state`; both bases are watched.
- Read-only: `find` plus `stat`. Case 8 of the unit test checks the watched tree is byte-identical after snapshot and diff.
- Live writers: a kit hook appends to `hooks/*.log` on every tool call, another session appends to `proof-overrides.log`, another `run-all` appends to `suite-times.tsv`. All three tripped the first strict guard during this task. A pre-existing file that only grew is judged by the bytes it gained: a temp path (`/tmp/`, `/var/folders/`, `/private/var/`, the expanded `$TMPDIR`) means a test wrote it and fails; anything else is a live write and passes. Created and removed entries, and files that shrank or changed in place, always fail. `CI` set or `KIT_HOST_STATE_GUARD_STRICT=1` turns the tolerance off.
- Attribution: a worker records each suite's start and end second; the report lists the suites whose window holds a changed file's mtime. Parallel suites can share a window, so the list is a suspect list, not a verdict.
- Knobs: `KIT_HOST_STATE_GUARD=off`, `KIT_HOST_STATE_GUARD_IGNORE=<ere>`, `KIT_HOST_STATE_GUARD_STRICT=1`.

## Residual risk

- An append by a test to a pre-existing real log whose bytes name no temp path passes the default guard. CI is strict.
- The guard sees only the two kit dirs under the state base. Suites that write elsewhere under the real HOME (for example `~/.claude/dwarves-kit`) are not covered.
- 63 suites that mention adopt, install or kit-migrate and 351 others were swept once; a suite added later is covered only by the run-all guard.
