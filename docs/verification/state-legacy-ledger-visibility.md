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
== 4 fresh host ==
== 5 a symlink anywhere refuses the state move, nothing is written through it ==
== 6 a partial copy never writes the sentinel ==
pass=75 fail=0
Verdict: PASS
```

The case mirrors the live Mini state: `devkit/logs` holds `.migrated`, `hooks/.migrated`, `ship-gate.log`, `hooks/ship-gate.log`, `slop-seen-1.tsv` and one stray `runs/other.log`, while `dwarves-kit/logs/runs` holds the real ledgers. Every test runs under `env -i` with a temp `HOME` and `XDG_STATE_HOME`; no host dir is read or written.

Section 5 plants a real corpus behind each link (`evil/logs/runs/p.log`) and an empty `sink` dir for destination links, snapshots both trees (names and checksums) before and after `kit-migrate.sh`, and asserts zero change, no `.state-migrated`, no `.migrated`, and a refusal line on stderr. Links covered: `dwarves-kit` (parent), `dwarves-kit/logs` (leaf), `devkit` and `devkit/logs` (destination), `devkit/logs/runs` (intermediate), and a link inside the old corpus. Section 6 locks a `runs/sub` dir and a `runs/locked.log` file with `chmod 000`, proves no sentinel and the resolver still reading the old dir, then restores the mode and proves the next run completes the move. The cases skip themselves when the user can read a `chmod 000` entry (root); they ran here.

Also green: `bash tests/run-all.sh`, `tests/test-devkit-runtime-defaults.sh` (53 passed), `tests/test-migrate-sentinel.sh`, `tests/test-hook-log-dir.sh`, `tests/test-ledger-durability.sh`, and `shellcheck -S warning` on the changed shell files.

## Negative control

The current test run against the previous library code (`git archive 4182a5f7` with the new test copied in):

```
Command: bash tests/test-state-legacy-ledger.sh   (library code at 4182a5f7)
Exit: 1
Output:
  FAIL parent symlink (dwarves-kit -> evil): no .state-migrated anywhere: want '0' got '1'
  FAIL parent symlink (dwarves-kit -> evil): no .migrated anywhere: want '0' got '2'
  FAIL parent symlink (dwarves-kit -> evil): planted file never reaches devkit: want '0' got '1'
  FAIL leaf symlink (dwarves-kit/logs -> evil): no .migrated anywhere: want '0' got '2'
  FAIL destination symlink (devkit -> sink): nothing written into the link target (sink): want 'same' got ''
  FAIL destination symlink (devkit/logs -> sink): nothing written into the link target (sink): want 'same' got ''
  FAIL symlink inside the old corpus: no .state-migrated anywhere: want '0' got '1'
  FAIL unreadable subdir: no .state-migrated: want 'n' got 'y'
  FAIL unreadable subdir: the resolver keeps reading the old dir: want '<tmp>/state/dwarves-kit/logs' got '<tmp>/state/devkit/logs'
  FAIL unreadable file: no .migrated written into the old dir: want 'n' got 'y'
  (18 more FAIL lines)
pass=47 fail=28
Verdict: RED (28 failures), GREEN on the fix
```

The earlier symlink test planted `evil/runs/p.log` without the `logs/` level, so it could not fail. The section 4 test of the first revision of this proof was vacuous; section 5 replaces it.

Against the original `4e5d4bc9` tree the first revision of this test failed 10 of 22 checks (`gate-ledger show` returned nothing for legacy runs).

## Rollback

Revert the commit. The old resolver returns, and the old `dwarves-kit/logs` dir was never modified, so nothing is lost. A host that already ran `kit-migrate.sh` keeps a `devkit/logs` copy plus the `.state-migrated` file; deleting that file (or ignoring it after the revert) is harmless.

## Not proven

- The live Mini and Air dirs were not touched; the live copy happens when `kit-migrate.sh` runs there.
- A file present in both dirs keeps the devkit copy (no-clobber). On the Mini, `ssh-identity-arguments.log` was copied by hand earlier; if the old copy has gates the devkit copy lacks, those need a manual merge.
- Any symlink in either tree refuses the whole move until the link is removed; the reason lands in `devkit/logs/.state-migrate-refused` and on stderr. Until then hosts keep reading the old dir.
- A race between the link checks and the copy is not closed; the install-time move is single-user.
- State entries resolved by `lib/config/data-path.sh` (cursors, caches) keep their per-entry rule; hook logs do not write there.
