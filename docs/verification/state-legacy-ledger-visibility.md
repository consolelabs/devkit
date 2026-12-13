# Verification: state-legacy-ledger-visibility

Verdict: works. A hook log or marker written into `<state>/devkit/logs` no longer hides the run ledgers in `<state>/dwarves-kit/logs`. The root flips only after `kit-migrate.sh` copies the old dir (no-clobber, source kept) and sets `devkit/logs/.state-migrated`. Fixes #1313.

Scope: the run-log root resolvers (`kit-log-dir.sh`, `flick.sh`, `precedent` inventory, `stats` config, `bench` events) plus the new state move in `kit-migrate.sh`. Off `4e5d4bc9`. Lane: `normal`.

## Green run

```
Command: bash tests/test-state-legacy-ledger.sh
Exit: 0
Output:
== 1 hook writes in devkit/logs never hide the legacy run ledgers ==
== 2 kit-migrate: no-clobber copy, source untouched, then the root flips ==
== 3 explicit overrides still win, with or without the sentinel ==
== 4 fresh host and symlinked legacy ==
pass=22 fail=0
Verdict: PASS
```

The case mirrors the live Mini state: `devkit/logs` holds `.migrated`, `hooks/.migrated`, `ship-gate.log`, `hooks/ship-gate.log`, `slop-seen-1.tsv` and one stray `runs/other.log`, while `dwarves-kit/logs/runs` holds the real ledgers. Every test runs under `env -i` with a temp `HOME` and `XDG_STATE_HOME`; no host dir is read or written.

Also green: `bash tests/run-all.sh` (79 suites, 0 failed), `tests/test-devkit-runtime-defaults.sh` (53 passed), `tests/test-migrate-sentinel.sh`, `tests/test-hook-log-dir.sh`, `tests/test-ledger-durability.sh`, `tests/test-data-root.sh`, `tests/test-flick.sh`, `tests/test-clean-room.sh`, and `shellcheck -S warning` on the changed shell files.

## Negative control

The new test run against the pre-fix tree (`git archive 4e5d4bc9`, new test copied in):

```
Command: bash tests/test-state-legacy-ledger.sh   (pre-fix tree 4e5d4bc9)
Exit: 1
Output:
  FAIL resolver stays on the legacy corpus: want '<tmp>/state/dwarves-kit/logs' got '<tmp>/state/devkit/logs'
  FAIL gate-ledger show finds run-a: want 'legacy gate a' got ''
  FAIL gate-ledger show finds run-b: want 'legacy gate b' got ''
  FAIL a stray run file in devkit/logs/runs still does not flip the root: want '<tmp>/state/dwarves-kit/logs' got '<tmp>/state/devkit/logs'
  FAIL ...and run-a is still visible: want 'legacy gate a' got ''
  FAIL bench default_log_dir mirrors the resolver: want '<tmp>/state/dwarves-kit/logs' got '<tmp>/state/devkit/logs'
  FAIL stats kit_log_dir follows the resolver: want '<tmp>/state/dwarves-kit/logs' got '<tmp>/state/devkit/logs'
  FAIL sentinel written: want 'y' got 'n'
  FAIL legacy-only run copied in: want 'legacy-only' got ''
  FAIL run-b copied in: want 'legacy gate b' got ''
pass=12 fail=10
Verdict: RED (10 failures), GREEN on the fix
```

`gate-ledger show` returns nothing for a legacy run on the pre-fix tree: the exact symptom behind "ship-gate reports every full-lane gate as missing".

## Rollback

Revert the commit. The old resolver returns, and the old `dwarves-kit/logs` dir was never modified, so nothing is lost. A host that already ran `kit-migrate.sh` keeps a `devkit/logs` copy plus the `.state-migrated` file; deleting that file (or ignoring it after the revert) is harmless.

## Not proven

- The live Mini and Air dirs were not touched; the live copy happens when `kit-migrate.sh` runs there.
- A file present in both dirs keeps the devkit copy (no-clobber). On the Mini, `ssh-identity-arguments.log` was copied by hand earlier; if the old copy has gates the devkit copy lacks, those need a manual merge.
- State entries resolved by `lib/config/data-path.sh` (cursors, caches) keep their per-entry rule; hook logs do not write there.
