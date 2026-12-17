# Verification: sigpipe-printf-lib

Shell-only change: 114 quiet-grep pipe sites in `lib/` become here-strings or captures, and the SIGPIPE ratchet stops exempting `printf`/`echo` producers and lines that carry a here-string. The lint now judges every `| grep` on a line and follows a trailing `|` onto the next line. No visible surface.

## Cause

Under `set -o pipefail`, `printf '%s' "$x" | grep -q pat` fails with 141 when `grep -q` exits on its first match before `printf` finishes writing. A flaky-test worker captured `printf=141 grep=0` in `lib/wrap/report-lint.sh`. The ratchet `tests/test-pipefail-sigpipe-lint.sh` exempted `printf`/`echo` producers, so none of these sites were visible.

## Fix

- 110 sites in `lib/` (30 files, all subfolders except `lib/wrap/report-lint.sh`) now read `grep -q pat <<< "$x"`. Mechanical rewrite, one commit per `lib/` subfolder. The here-string adds one trailing newline, which `grep` treats as the line end; `printf '%s'` of an empty value now yields one empty line instead of none, and no converted pattern or `-F` needle can match an empty line.
- Three more sites were hidden by the lint's line-wide here-string skip (a compound line with a converted check and a second pipe): `lib/classify/task-type-classify.sh:77` and two in `lib/session/observe/tests/smoke.sh`. The skip is gone; they are fixed. `lib/skill-curator/tests/test-curate.sh:51` was hidden by the lint's last-`| grep`-only match and is fixed too. `lib/session/observe/tests/smoke.sh:682` captures the command output first, so a failing command still reads as failed.
- Two non-mechanical sites: `lib/adopt.sh` (`printf '' | grep -Eq` is a regex-compile probe, now `grep -Eq </dev/null`) and `lib/gate/dispatch-gate.sh` (`printf '%s\n%s\n' "$pa" "$pb"`, now `<<< "$pa"$'\n'"$pb"`).
- `lib/wrap/report-lint.sh` is untouched: its fix is PR 1333, still open. Its 25 sites sit in the small-producer baseline as a temporary row.
- Ratchet: `printf`/`echo` producers now count as sites. Under `lib/` the cap is 0. Elsewhere each file is capped by `tests/baselines/pipefail-sigpipe-small.tsv` (534 sites, may only shrink). The sharper lint also sees sites outside `lib/` it missed before (several per line, trailing-pipe continuations, lines with a here-string): their counts joined `pipefail-sigpipe.tsv` (293 total) and the small baseline. The `lib/session/observe/tests/smoke.sh` row left `pipefail-sigpipe.tsv` because its site is fixed.

## Ratchet count

| State | `lib/` sites | Outside `lib/` | Total |
|---|---|---|---|
| Exemption dropped, before the fix (old detector) | 132 | 495 | 627 |
| After the fix (new detector) | 25 (all `report-lint.sh`, baselined, temporary) | baselined | 293 + 534 baselined, 0 new |

## Proof

```text
Command: bash tests/test-pipefail-sigpipe-lint.sh
Exit: 0
Output:
  pipefail-sigpipe: 697 files scanned (542 with pipefail), 293 baseline, 534 printf/echo baseline, 0 new
  ok - the kit tree is clean
  ok - negative control: printf piped to quiet grep under lib/ fails (exit 1: lib/small.sh:4: ...)
  ok - negative control: printf piped to quiet grep outside lib/ with no small baseline fails
  ok - ratchet control: printf site at its small baseline (1 <= 1) passes
  ok - ratchet control: printf sites above the small baseline (2 > 1) fail
  ok - negative control: here-string plus a real pipe on one line still fails
  ok - negative control: two unbounded pipes on one line against a baseline of 1 fails
  ok - negative control: printf piped across a line break into quiet grep fails
  test-pipefail-sigpipe-lint.sh: 13 passed, 0 failed
```

```text
Command: bash tests/run-all.sh --changed --time   # nice -n 10, host load 33 (over the 16 warn line)
Exit: 1 (one suite)
Output:
  run-all: 228 suites run, 0 skipped for missing tooling
  227 ok; FAILED -> test-shared-lookups ("the marked hits are exactly the pinned list")
```

`test-shared-lookups` failed only under the loaded full run. Re-run alone it passes 3 of 3 (`all 15 passed`) and passes through `bash tests/run-all.sh --only test-shared-lookups`. No marker line is in the diff. Treated as a load flake.

## Negative control

Same tree with `lib/` restored to `origin/master` (`git checkout origin/master -- lib`), new lint:

```text
Command: bash tests/test-pipefail-sigpipe-lint.sh "$PWD"   # lib/ at origin/master
Exit: 1
Output:
  pipefail-sigpipe: 697 files scanned (542 with pipefail), 293 baseline, 534 printf/echo baseline, 114 new
  (114 lib/ lines named, e.g. lib/classify/lane-classify.sh:159 ... pipefail SIGPIPE risk (printf/echo | grep -q ...))
```

Verdict: RED, as expected. The same lint passes on this branch.

`lib/` restored to this branch: exit 0, 0 new. The suite also plants a new `printf | grep -q` site under `lib/` (fixture `lib/small.sh`) and expects RED.

## Risk

Behavior is unchanged for every converted site apart from removing the SIGPIPE path. Rollback: revert the commits.
