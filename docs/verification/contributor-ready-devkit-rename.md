# Verification: contributor-ready devkit rename wave (1B + 1C)

One wave PR combining the dwarves-kit to devkit rename with its dual-path compat shim (Track 1B) and the contributor-ready docs plus release automation (Track 1C), integrated on master at `4b8de3bb` (post-#1288). Both merges applied with zero conflicts.

## What ships

- `install.sh` install root `~/.claude/devkit`; an existing `~/.claude/dwarves-kit` migrates entry by entry (`logs/`, `state/`, `tool-policy.json` merged without overwriting) and ends as a symlink to `devkit`, so settings.json hook commands and every `bash ~/.claude/dwarves-kit/...` doc path keep resolving. The move refuses on an unknown non-symlink file or on data that differs between the roots.
- Operator config `~/.config/devkit` with `~/.config/dwarves-kit` fallback while only the old dir holds the file. `~/.local/state/dwarves-kit` and `DWARVES_*` env names unchanged.
- Marketplace `devkit` (`kit@devkit`); old `dwarves-marketplace` installs keep updating by that name in Claude Code only. Codex does not: it logs `upgraded marketplace name ... does not match`, stays on the old version, and will not add the same repo a second time (`already added`), so the old plugin and marketplace must be removed first (steps: `docs/reference/install.md`, "Codex plugin").
- `.github/workflows/release.yml`: `v*` tag or manual dispatch verifies tag == VERSION, extracts the CHANGELOG section, builds a checksummed `git archive` tarball, creates or updates the GitHub Release.
- CONTRIBUTING fast dev loop, v2.4.0 multi-agent README, 20 refreshed public docs; integration-layer doc sync of the renamed defaults (module-registry, hooks.md, consumer-contract, runtime and adopt guides, release runbook, vendored-mod and plugin-check READMEs) and the `[Unreleased]` changelog entries.

## Green run

| Check | Command | Exit | Result |
|---|---|---|---|
| Rename compat suite | `bash tests/test-devkit-rename-compat.sh` | 0 | PASS test-devkit-rename-compat (7 sections) |
| Codex hook pins | `bash tests/test-codex-hooks.sh` | 0 | 117 passed, 0 failed |
| Hook behavior | `bash tests/test-hooks.sh` | 0 | PASS (inside the affected run) |
| wrap land | `bash tests/test-wrap-land.sh` | 0 | PASS (inside the affected run) |
| mktemp cleanup lint | `bash tests/test-mktemp-cleanup.sh` | 0 | 78 shell files, 89 mktemp sites, all guarded or marked keep |
| mktemp template guard | `bash tests/test-mktemp-template-guard.sh` | 0 | 11 passed, 0 failed |
| Operator pin | `bash tests/test-operator-pin.sh` | 0 | 4 passed, 0 failed |
| bash 3.2 parse | `bash tests/test-bash32-parse.sh` | 0 | 274 shipped shell files parsed, PASS under /bin/bash (3.2) |
| No personal paths | `bash tests/test-no-personal-paths.sh` | 0 | Passed: 7 / 7 |
| shellcheck | `shellcheck -S warning` on all 41 changed `.sh` files | 0 | 0 warnings |
| Repo lint gate | `bash scripts/check.sh` | 0 | all clear (946/946 meta, owners, secret-scan, six gardener lints) |
| Feature registry | `bash lib/registry/feature-registry.sh check` | 0 | `docs/reference/FEATURES.md` is fresh |
| release.yml lint | `actionlint .github/workflows/release.yml` + YAML parse | 0 | clean |
| repokit | `repokit check` | 0 | 31 of 32 pass, 1 waived |
| Diff-scoped suites | `bin/test-affected --base origin/master` (what `tests/run-all.sh --changed` dispatches) | 0 | 209 selected, 208 pass, 0 fail, 1 timeout, 1 uncovered |
| Timed-out suite alone | `bin/test-affected --run-one <out> tests/test-wrap-apply.sh 900` | 0 | all 469 passed in 253s (the 236s p95 budget was tight on this host; no assertion failed) |

Verdict: PASS

## Negative control

`tests/test-devkit-rename-compat.sh` section 5 plants a file the kit does not own (`notes.txt` holding `my own notes`) plus real `logs/` and `state/` data and a `lib` symlink inside a sandboxed `~/.claude/dwarves-kit`, then runs `install.sh` against it.

```
Command: run_install "$H5"   # bash install.sh with HOME=<sandbox>
Exit: non-zero
Output:
  ok   unknown file: install refuses (exit non-zero)
  ok   unknown file: the error names it
  ok   unknown file: kept intact
  ok   unknown file: old root still a real dir
  ok   unknown file: old root links untouched
  ok   unknown file: no devkit root made
  ok   unknown file (old root): logs/keep.log byte for byte
  ok   unknown file (old root): state/keep.json byte for byte
  ok   unknown file (old root): nested state file kept
Verdict: RED, as expected (install.sh prints "<root> holds files the kit does not know: notes.txt", moves nothing, exits 1; the user file, the symlinked lib and every seeded byte survive)
```

Companion RED: when both roots hold a differing `logs/keep.log`, the install also refuses before moving anything and the newer `~/.claude/devkit` file is not clobbered (`ok   data conflict: ...`).

## Dual-path stays green

Sections 1-4 and 6-7 of the same suite cover the green side of the fence: a fresh install makes `devkit` the real root and `dwarves-kit` the link (a hook file resolves through both names, settings.json hook commands keep their old-root spelling, a re-run changes nothing); a plugin-compat upgrade keeps `logs/` and `state/` byte for byte through both names; a full bash-install upgrade moves copied `lib/` and the stamp; pre-install code reads `~/.config/dwarves-kit` until a devkit file exists; and `--uninstall` keeps the data and the old path to it, dropping the link only once the root is empty, and still works on a never-upgraded old root.

## Not verified

A live host `bash install.sh` run against a real `~/.claude` (the suite exercises the same code path under a sandbox HOME) and an actual `v*` tag firing `release.yml` (actionlint plus a YAML parse only; the job has not run in CI).

## Recorded run

```
Command: bash tests/test-codex-hooks.sh
Exit: 0
Output:
  117 passed, 0 failed
```

```
Command: bin/test-affected --base origin/master
Exit: 0
Output:
  PASS tests/test-devkit-rename-compat.sh
  PASS tests/test-codex-hooks.sh
  PASS tests/test-hooks.sh
  PASS tests/test-wrap-land.sh
  ...
  TIMEOUT tests/test-wrap-apply.sh (limit 236s)
      | killed at 236s; no assertion failed, the suite ran out of time
  test-affected: 209 selected, 208 pass, 0 cached, 0 fail, 1 timeout, 1 uncovered
```

```
Command: bin/test-affected --run-one <out> tests/test-wrap-apply.sh 900 rerun1
Exit: 0
Output:
  test-wrap-apply: all 469 passed
```

```
Command: bash scripts/check.sh
Exit: 0
Output:
  === Results ===
  Passed: 946 / 946
  All meta tests passed.
  check: all clear
```

## Rollback

Revert path if this wave misbehaves on a live host:

1. Revert the merge and doc commits on master (`git revert` of this wave PR). The 1B compat shim keeps `~/.claude/dwarves-kit` resolving either way, so a revert does not strand a host that already moved to `~/.claude/devkit`.
2. On a host that already ran the new `install.sh`, `bash install.sh --uninstall` keeps `logs/` and `state/` data and the old-path view to it; reinstalling the previous tag recreates `~/.claude/dwarves-kit` as a real root over the same data.
3. `~/.config/devkit` falls back to `~/.config/dwarves-kit` whenever only the old dir holds the file, so an operator config written for either name survives the revert.
