# Verification: devkit runtime defaults

Verdict: works. State, cache and run-log defaults now resolve to `devkit` dirs, `DEVKIT_*` names win, and every old `dwarves-kit` dir and `DWARVES_KIT*` name keeps working with no data move.

Scope: PR 2 of 2 (runtime state, cache and variable defaults). The adopt and docs rename shipped in the PR before. Off `origin/master` `9416976f`. Lane: `normal` (`lane-classify.sh classify`).

## Result

| Check | Result |
|---|---|
| Fresh host resolves to devkit dirs and names | PASS (`tests/test-devkit-runtime-defaults.sh` section 1) |
| Old state, cache and log dirs keep being read, data intact | PASS (sections 2 and 3) |
| `DWARVES_KIT*` still works alone, `DEVKIT*` wins when both are set | PASS (section 4) |
| `install.sh` compat shims untouched and tested | PASS (section 5 plus `tests/test-devkit-rename-compat.sh`) |
| Negative control: old state and cache fallback broken | RED, restored GREEN |
| Negative control: old run-log dir fallback broken | RED, restored GREEN |
| Negative control: legacy `DWARVES_KIT*` fallback broken | RED, restored GREEN |
| Negative control: precedence flipped (legacy beats devkit) | RED, restored GREEN |
| Focused suites on `/bin/bash` 3.2.57 | 14 of 14 green |
| Focused suites on Homebrew bash 5.3.20 | 14 of 14 green |
| Full `tests/run-all.sh` (237 suites) | 235 green; `test-adopt` fixed after the run; `test-bin-forwarders` red here and red on a clean `origin/master` export |
| `bash lib/codex/repin.sh check` | all pins fresh |
| Excluded history docs touched | 0 files |

## Names: preferred and legacy fallback

Order for every variable: `DEVKIT*` first, then the legacy `DWARVES_KIT*`, then the default.

| Preferred | Legacy fallback | Meaning |
|---|---|---|
| `DEVKIT` | `DWARVES_KIT` | kit install root |
| `DEVKIT_HOME` | `DWARVES_KIT_HOME` | alias of the install root |
| `DEVKIT_LOG_DIR` | `DWARVES_KIT_LOG_DIR` | run-log root (`KIT_LEDGER_DIR` still beats both) |
| `DEVKIT_DEBUG` | `DWARVES_KIT_DEBUG` | verbose hook logging |
| `DEVKIT_INVOCATION_CWD` | `DWARVES_KIT_INVOCATION_CWD` | hook's true cwd (`anchor-root.sh` exports both) |
| `DEVKIT_LANES_D` | `DWARVES_KIT_LANES_D` | lane drop-in dir |
| `DEVKIT_SESSION_MARKER` | `DWARVES_KIT_SESSION_MARKER` | slop-cleaner session marker path |
| `DEVKIT_SKIP_CODEX_PIN` | `DWARVES_KIT_SKIP_CODEX_PIN` | ship-gate escape |
| `DEVKIT_SKIP_REGISTRY_FRESHNESS` | `DWARVES_KIT_SKIP_REGISTRY_FRESHNESS` | ship-gate escape |
| `DEVKIT_SKIP_DOC_PROJECTION` | `DWARVES_KIT_SKIP_DOC_PROJECTION` | ship-gate escape |
| `DEVKIT_SKIP_BOARD_ROW_GATE` | `DWARVES_KIT_SKIP_BOARD_ROW_GATE` | board-row gate kill switch |
| `DEVKIT_PRINT_CDDIR` | `DWARVES_KIT_PRINT_CDDIR` | ship-gate debug print |
| `DEVKIT_LICENSE` | `DWARVES_KIT_LICENSE` | `bin/activate` keyfile |
| `DEVKIT_LIB` | `DWARVES_KIT_LIB` | stats kit lib dir (Python) |
| `DEVKIT_ROOT` | `DWARVES_KIT_ROOT` | bench kit root hint (Python) |

| Kind | Preferred path | Legacy fallback (used while it holds data and the devkit path holds none) |
|---|---|---|
| state | `${XDG_STATE_HOME:-~/.local/state}/devkit/<name>` | `${XDG_STATE_HOME:-~/.local/state}/dwarves-kit/<name>`, then the entry's older path such as `~/.claude/dwarves-kit/state/<name>` |
| cache | `${XDG_CACHE_HOME:-~/.cache}/devkit/<name>` | `${XDG_CACHE_HOME:-~/.cache}/dwarves-kit/<name>`, then the older `~/.claude/dwarves-kit/state/<name>` |
| run logs | `${XDG_STATE_HOME:-~/.local/state}/devkit/logs` | `${XDG_STATE_HOME:-~/.local/state}/dwarves-kit/logs` |
| output offload cache | `${XDG_CACHE_HOME:-~/.cache}/devkit/offload` | `${XDG_CACHE_HOME:-~/.cache}/dwarves-kit/offload` (kept while the devkit dir is absent) |

Path precedence, first hit wins: explicit entry variable (such as `HARVEST_STATE_DIR`), then `KIT_DATA_ROOT` or `[data] root`, then a devkit dir that holds data, then an old dwarves-kit dir that holds data, then the devkit default. An empty dir never hides old data. Resolving creates nothing. One ledger never splits: the first dir that holds data serves the whole entry.

Not changed on purpose: `install.sh`, `~/Library/Logs/dwarves-kit` (loaded launchd plists), `/tmp/.dwarves-kit-session-start*` markers, the `dwarves-kit-spec-reserve` temp dir, the hermes skills stamp file name, `DWARVES_BOARD_CONFIG` and `DWARVES_HERMES_LINKS` (not `DWARVES_KIT*` names), the printed `$DWARVES_KIT/bin/proof-capture` hint in `proof-gate.sh` (tests pin it), dated specs, retros, handoffs, ADRs and `CHANGELOG.md`.

## Proof: new suite

```text
Command: bash tests/test-devkit-runtime-defaults.sh
Exit: 0
Output:
== 1 fresh host: devkit names ==
== 2 existing host: old state and cache keep working ==
== 3 run-log root ==
== 4 env names ==
== 5 install.sh compat shims stay ==

test-devkit-runtime-defaults: 52 passed, 0 failed
```

The same command under `/bin/bash` 3.2.57 and Homebrew bash 5.3.20 printed 52 passed, 0 failed each.

## Proof: focused suites on both shells

Suites: `test-devkit-runtime-defaults`, `test-data-root`, `test-hook-log-dir`, `test-migrate-sentinel`, `test-config-registry`, `test-config-find-row`, `test-config-seams`, `test-devkit-rename-compat`, `test-board-row-gate`, `test-ship-gate-cd-var`, `test-lane-effective`, `test-gate-ledger-history`, `test-codex-hooks`, `lib/telemetry/tests/smoke.sh`. `test-lanes-data` ran on 3.2 alone (about 160 s, green when run alone; one red when four suites ran at once).

| Shell | Suites | Exit codes |
|---|---|---|
| `/bin/bash` 3.2.57 | 14 | all 0 |
| Homebrew bash 5.3.20 | 14 | all 0 |

## Proof: negative controls (`lib/gate/negctl.sh`)

Each control mutates real code, runs one section of the new suite, expects RED, restores, expects GREEN. The mutations are one-line `sed` edits that disable the named fallback.

### 1 Old state and cache fallback broken (section 2)

Mutation: the old XDG dir branch and the legacy-path branch in `lib/config/data-path.sh` forced off.

```text
## Negative control (negctl)
Command: bash tests/test-devkit-runtime-defaults.sh 2
Exit: 0 (green before mutation)
Output:
  == 2 existing host: old state and cache keep working ==
  
  test-devkit-runtime-defaults: 14 passed, 0 failed

Mutation: bash mut-state.sh
Changed: lib/config/data-path.sh
Exit: 1 (under mutation, RED expected)
Output:
  cat: <tmp>/h.brfOlc/.local/state/devkit/harvest/sweep/cursor.json: No such file or directory
    FAIL the cursor is intact through the resolved path: want 'cursor' got ''
  cat: <tmp>/h.brfOlc/.cache/devkit/context-hints/s1.json: No such file or directory
    FAIL the cache file is intact through the resolved path: want 'timer' got ''
    FAIL ...under a custom XDG_STATE_HOME: want '<tmp>/h.brfOlc/xs/dwarves-kit/harvest' got '<tmp>/h.brfOlc/xs/devkit/harvest'
    FAIL an empty devkit dir does not hide the old data: want '<tmp>/h.brfOlc/.local/state/dwarves-kit/harvest' got '<tmp>/h.brfOlc/.local/state/devkit/harvest'
    FAIL the ~/.claude legacy path still resolves: want '<tmp>/h.FqMX8F/.claude/dwarves-kit/state/intake-sweep' got '<tmp>/h.FqMX8F/.local/state/devkit/intake-sweep'
    FAIL old XDG data wins over the ~/.claude legacy path: want '<tmp>/h.FqMX8F/.local/state/dwarves-kit/intake-sweep' got '<tmp>/h.FqMX8F/.local/state/devkit/intake-s...
  
  test-devkit-runtime-defaults: 5 passed, 9 failed

Restore: git checkout HEAD -- lib/config/data-path.sh
Exit: 0 (green after restore)
Verdict: PASS
Verdict: RED (the broken fallback failed the section; the restore passed it)
```

### 2 Old run-log dir fallback broken (section 3)

Mutation: the old `dwarves-kit/logs` branch in `lib/telemetry/kit-log-dir.sh` forced off.

```text
## Negative control (negctl)
Command: bash tests/test-devkit-runtime-defaults.sh 3
Exit: 0 (green before mutation)
Output:
  == 3 run-log root ==
  
  test-devkit-runtime-defaults: 11 passed, 0 failed

Mutation: bash mut-logdir.sh
Changed: lib/telemetry/kit-log-dir.sh
Exit: 1 (under mutation, RED expected)
Output:
  == 3 run-log root ==
    FAIL old logs dir with data is kept: want '<tmp>/h.7OJvju/.local/state/dwarves-kit/logs' got '<tmp>/h.7OJvju/.local/state/devkit/logs'
  cat: <tmp>/h.7OJvju/.local/state/devkit/logs/runs/r1.log: No such file or directory
    FAIL the old corpus is readable at the resolved root: want 'run' got ''
    FAIL an empty devkit logs dir does not hide the corpus: want '<tmp>/h.7OJvju/.local/state/dwarves-kit/logs' got '<tmp>/h.7OJvju/.local/state/devkit/logs'
  
  test-devkit-runtime-defaults: 8 passed, 3 failed

Restore: git checkout HEAD -- lib/telemetry/kit-log-dir.sh
Exit: 0 (green after restore)
Verdict: PASS
Verdict: RED (the broken fallback failed the section; the restore passed it)
```

### 3 Legacy `DWARVES_KIT*` fallback broken (sections 3 and 4)

Mutation: the `DWARVES_KIT`, `DWARVES_KIT_HOME`, `DWARVES_KIT_LANES_D`, `DWARVES_KIT_PRINT_CDDIR` and `DWARVES_KIT_LOG_DIR` reads removed in four files.

```text
## Negative control (negctl)
Command: bash tests/test-devkit-runtime-defaults.sh 3 4
Exit: 0 (green before mutation)
Output:
  == 3 run-log root ==
  == 4 env names ==
  
  test-devkit-runtime-defaults: 26 passed, 0 failed

Mutation: bash mut-env.sh
Changed: hooks/ship-gate.sh, lib/config/kit-config.sh, lib/gate/lane-data.sh, lib/telemetry/kit-log-dir.sh
Exit: 1 (under mutation, RED expected)
Output:
  == 3 run-log root ==
    FAIL DWARVES_KIT_LOG_DIR still pins the root: want '<tmp>/h.2TYHhc/old' got '<tmp>/h.2TYHhc/.local/state/devkit/logs'
  == 4 env names ==
    FAIL kit root: DWARVES_KIT works alone: want '/o/kit.toml' got '<tmp>/h.I3ND4h/.claude/devkit/kit.toml'
    FAIL kit root: DWARVES_KIT_HOME works alone: want '/oh/kit.toml' got '<tmp>/h.I3ND4h/.claude/devkit/kit.toml'
    FAIL lanes dir: DWARVES_KIT_LANES_D works alone: want '1' got '0'
    FAIL print switch: DWARVES_KIT_PRINT_CDDIR works alone: want '<tmp>/h.I3ND4h' got ''
  
  test-devkit-runtime-defaults: 21 passed, 5 failed

Restore: git checkout HEAD -- hooks/ship-gate.sh lib/config/kit-config.sh lib/gate/lane-data.sh lib/telemetry/kit-log-dir.sh
Exit: 0 (green after restore)
Verdict: PASS
Verdict: RED (the broken fallback failed the section; the restore passed it)
```

### 4 Precedence flipped (section 4)

Mutation: the legacy name placed ahead of the devkit name for the lanes dir and the print switch.

```text
## Negative control (negctl)
Command: bash tests/test-devkit-runtime-defaults.sh 4
Exit: 0 (green before mutation)
Output:
  == 4 env names ==
  
  test-devkit-runtime-defaults: 15 passed, 0 failed

Mutation: bash mut-prec.sh
Changed: hooks/ship-gate.sh, lib/gate/lane-data.sh
Exit: 1 (under mutation, RED expected)
Output:
  == 4 env names ==
    FAIL lanes dir: DEVKIT_LANES_D beats the legacy var (new lane seen): want '1' got '0'
    FAIL lanes dir: ...and the legacy dir is not read: want '0' got '1'
    FAIL print switch: DEVKIT_PRINT_CDDIR=0 beats DWARVES_KIT_PRINT_CDDIR=1: want '' got '<tmp>/h.GakP7B'
  
  test-devkit-runtime-defaults: 12 passed, 3 failed

Restore: git checkout HEAD -- hooks/ship-gate.sh lib/gate/lane-data.sh
Exit: 0 (green after restore)
Verdict: PASS
Verdict: RED (the broken fallback failed the section; the restore passed it)
```

## Proof: full suite

```text
Command: bash tests/run-all.sh --time
Exit: 1
Output:
run-all: 237 suites, 4 at a time, 1 serial
run-all: FAILED -> test-adopt test-bin-forwarders
run-all: 237 suites run, 0 skipped for missing tooling
```

Triage of the two red suites:

| Suite | Cause | Status |
|---|---|---|
| `test-adopt` | `lib/adopt/agents-known.sha256` lacked the hash of the edited `AGENTS.md` | fixed by adding that one line; `bash tests/test-adopt.sh` then printed `PASS=100 FAIL=0` |
| `test-bin-forwarders` | `precedent find --surface records` exits 141 (SIGPIPE) on this host's large run corpus | not caused by this change: a clean `git archive` export of `origin/master` fails the same assertion |

A first full run had 11 red suites. Nine asserted the old default dirs or a stale generated file and were updated: `test-clean-room`, `test-flick`, `test-hooks`, `test-ledger-durability`, `test-spec-drift-guard`, `test-ui-acceptance-verifier`, `test-citation-guard-parity`, `test-meta-docs-registry` (regenerated `docs/reference/FEATURES.md`) and `test-contributor-contract` (refreshed the Cursor mirror of `AGENTS.md`). All nine pass in the second full run.

## Rollback

| Step | Action |
|---|---|
| Undo the code | revert the merge commit; nothing was moved or deleted, so old dirs are untouched |
| Data written to a devkit dir after the upgrade | copy it back: `cp -Rn ~/.local/state/devkit/. ~/.local/state/dwarves-kit/` (same for the cache dir) |
| Pin one entry to an old dir without a revert | set its variable, for example `DWARVES_KIT_LOG_DIR` or `HARVEST_STATE_DIR` |
| Pin the whole data root | set `KIT_DATA_ROOT` |

Risk: a process started with a different `XDG_STATE_HOME` than the one that wrote the data resolves a different dir. That was true before this change, and `config data where` shows the answer.
