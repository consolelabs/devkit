# Verification -- ship-gate-batch-override-and-cut-docs-gate

Three changes to the ship gate, from the 2026-12-17 profiling (7 of 7 hard-path PRs needed 12 hand overrides each, 0 bugs caught; `stats anomalies` flagged `gate=docs ran=780 caught_true=0 action=CUT`).

```
gate-ledger.sh override-all <rid> "<reason>"   one audited row per missing required gate, via=all, reason 10+ chars
hooks/ship-gate.sh  a push of one feature branch  missing proof and missing ledger steps print as a notice, the push goes through
hooks/ship-gate.sh  a PR merge, wrap verbs     the same gaps block, with one Fix: command
lib/gate/merge-refs.sh                         finds a PR merge anywhere in the text of a call; no certain PR number, no merge
lib/gate/push-refs.sh                          unchanged from master
docs gate                                      gone from normal, full, backfill; stays a known phase name; old rows parse
```

Everything else that stopped a push still stops it. `lib/goal/mega-merge.sh` runs the same ledger rules directly; its refusal text changed with the shared messages.

## Push side

```
Command: bash tests/test-ship-gate-bypasses.sh; bash tests/test-ship-gate-cd-var.sh; bash tests/test-ship-gate-default-push.sh; bash tests/test-ship-gate-command-words.sh; bash tests/test-ship-gate-refs-block.sh; bash tests/test-ship-gate-feature-push.sh
Exit: 0
Output:
test-ship-gate-bypasses       passed 738, failed 0   (every case of the four reviews, pushes and merges)
test-ship-gate-cd-var         PASS=117 FAIL=0   (master's file, unchanged)
test-ship-gate-default-push   PASS=37 FAIL=0   (master's file, unchanged)
test-ship-gate-command-words  PASS=145 FAIL=0   (master's file, run at the merge stage)
test-ship-gate-refs-block     Results: 122 passed, 0 failed   (master's file; 2 rows read the new message at the merge stage)
test-ship-gate-feature-push   passed 41, failed 0
Verdict: PASS
```

- `lib/gate/push-refs.sh` is byte-identical to master's: `git diff origin/master -- lib/gate/push-refs.sh` prints nothing.
- A push case marked `open` in `tests/fixtures/ship-gate-bypasses/push.txt` is one that master lets through too. They go to the follow-up: https://github.com/consolelabs/devkit/issues/1359

The third review found three ways an unproven PR still merged. Its 101 saved cases and 14 more are in the suite, with 3 checks of an old `origin/main`. Run on the final suite, the code before the fix fails 30 of the 596 cases.

- `-R other/repo` in a message or a comment was read as the real repo. An unquoted `#13` was read as the PR number too.
- A `gh api` merge passed when the path was put together in the call.
- An old local `origin/main` made the proof of another PR look like part of this one. The hook now fetches the default branch first.

The fourth review found two more: a `gh api` address built with `printf`, a function or a joined variable, and a remote that never answers. Committed first, 44 of the new cases failed.

- The gate now reads each `gh api` call, its own method and its own address. A write whose address is not written out in full is refused.
- Times of the merge path, with a 30 second limit on the hook:

| Case | Exit | Seconds |
|---|---|---|
| live remote, proven PR | 0 | 2.1 |
| remote never answers | 2 | 10.3 |
| remote never answers, two merges | 2 | 10.6 |
| `gh pr view` never answers | 2 | 10.3 |
| nothing answers, another repo is named | 2 | 18.3 |

The version of the fourth review gives no answer in 30 seconds on the last four. No child process is left behind.

Real commands from recent sessions, old gate against new, in an adopted fixture repo:

```
merge-text commands:              0 of 139 newly refused
gh api reads:                     1 of 1594 newly refused (a Go file edit that quotes the call)
gh api writes:                    27 of 160 newly refused (a variable in the address, such as statuses/$SHA)
newly passed:                     0
```

Replays, each command run through the hook in a fixture repo on a feature branch. The audit corpus is every blocked ship-gate command of 30 days with its text (2,959; the audit labelled 2,951 false and 8 true). The gap runs use a branch that changes behavior and has no proof, so a proof block can show.

```
Command: replay.py <kit tree> (one hook run per command)
Exit: 0
Output:
audit corpus, master:                              2491 of 2951 false blocks still block
audit corpus, this branch:                         2491 of 2951 false blocks still block
audit corpus, branch without proof, master:        2951 of 2951 block, 460 of them for proof or ledger steps
audit corpus, branch without proof, this branch:   2491 of 2951 block, 0 of them for proof or ledger steps
1,500 commands never blocked before, master:       119 blocked
1,500 commands never blocked before, this branch:  123 blocked
139 real commands that hold merge text:            60 refused
Verdict: PASS
```

- 6 of the 8 true blocks are refused on both trees. The other 2 are drift checks on generated files, which need the real diff; those checks are unchanged.
- The parser's own false blocks stay, because the parser is master's. The follow-up owns them.
- Most of the 60 refused merge-text commands only mention a merge, inside a Python or document edit in the same call. The gate cannot tell that from a script that runs it. The others are merges with no clear PR number, or with a push in the same call.

## Override-all, docs cut, stage split

Recorded on an earlier version of this branch. The lease rows below read the older rule: a lease push of a feature branch now gets the notice.

```
Command: bash tests/test-gate-override-all.sh; bash tests/test-wrap-merge-gate.sh
Exit: 0
Output:
### override-all
override-all: writes one row per missing required gate
  PASS exit 0
  PASS check full passes afterwards
  PASS build keeps its ran row, no override for it
  PASS every other required gate has an override row
  PASS output names the phases written
  PASS docs is not one of the written phases
  PASS re-run writes nothing
RED: a weak or empty reason is refused and writes nothing
  PASS reason '' refused (64), no rows
  PASS reason 'short' refused (64), no rows
  PASS reason '123456789' refused (64), no rows
  PASS reason 'xxxxxxxxxxxx' refused (64), no rows
  PASS reason '<reason>' refused (64), no rows
  PASS reason '   ' refused (64), no rows
  PASS reason '   ok     ' refused (64), no rows
  PASS reason '123456789 ' refused (64), no rows
  PASS reason '  <reason>  ' refused (64), no rows
  PASS reason 'a        b' refused (64), no rows
  PASS reason '  xxxxxxxxxxxx  ' refused (64), no rows
  PASS missing reason argument refused (64)
  PASS unknown flag refused (64)
  PASS unknown lane fails closed (1)
  PASS the gates stay unmet after every refusal
override-all: --phases limits the set and refuses a gate that is not missing
  PASS subset written
  PASS a phase that already ran is refused (64), nothing written
  PASS an unknown phase is refused (64)
  PASS RED: --phases '' names nothing: refused (64), never 'all'
  PASS RED: --phases ',' names nothing: refused (64), never 'all'
  PASS RED: --phases ' , ' names nothing: refused (64), never 'all'
  PASS RED: --phases ',,' names nothing: refused (64), never 'all'
  PASS a repeated phase writes one row
  PASS a glob in --phases is a plain name, refused (64), nothing expanded
override-all: a shared reason does not trip the per-gate guard, and the guard still holds for hand overrides
  PASS hand override reusing the bulk reason on another gate is still refused (65)
override-all: the written rows stay valid ledger rows
  PASS rows pass the ledger-event conform contract
  PASS the writer tag is the only via field
docs gate cut: no lane requires it, old rows still parse
  PASS required tiny has no docs
  PASS plan tiny has no docs
  PASS required normal has no docs
  PASS plan normal has no docs
  PASS required full has no docs
  PASS plan full has no docs
  PASS required bug has no docs
  PASS plan bug has no docs
  PASS required backfill has no docs
  PASS plan backfill has no docs
  PASS show reads an old docs row
  PASS progress still renders
  PASS descent still renders
  PASS check reports only the real gaps, never docs
  PASS recording a docs row still works
  PASS a project lane override that still lists docs is accepted, not 'unknown phase'
  PASS and it still requires docs for that project
ship-gate: a feature push is never blocked on ledger gaps; the merge stage blocks and names override-all
  PASS feature push with the stage env UNSET (the real hook) passes (rc=0)
  PASS feature push with 12 unrun gates passes (rc=0)
  PASS the push notice (JSON) says the rules are enforced at merge and names override-all
  PASS the notice lists the missing gates, never docs
  PASS RED: the same branch at the merge stage is blocked (rc=2)
  PASS merge block lists several MISSING-GATE rows
  PASS merge block suggests the single override-all command
  PASS merge block never asks for docs
  PASS after override-all the merge stage passes
  PASS RED: a short reason leaves the merge stage blocked (fail closed)
  PASS RED: a push onto the default branch is still blocked at the push stage (rc=2)
  PASS RED: ... and with a branch refspec onto the default branch
  PASS RED: quoted "--force-with-lease" is blocked at the push stage
  PASS RED: escaped \--force-with-lease is blocked at the push stage
  PASS RED: --force-if-includes is blocked at the push stage
  PASS RED: a quoted +refspec is blocked at the push stage
  PASS RED: a plain +refspec is blocked at the push stage
  PASS the same branch without a force flag still passes at the push stage
  PASS RED: unknown stage value 'bogus' fails closed as merge (rc=2)
  PASS RED: unknown stage value 'PUSH' fails closed as merge (rc=2)
  PASS RED: unknown stage value 'Push' fails closed as merge (rc=2)
  PASS RED: unknown stage value 'merge1' fails closed as merge (rc=2)
  PASS RED: unknown stage value 'push ' fails closed as merge (rc=2)
  PASS stage env unset still defers (rc=0)
  PASS a deferred push writes exactly one OUTCOME ship end row, caught=false
  PASS RED: a force push (--force-with-lease) with gates missing is blocked even at the push stage
  PASS RED: a force push (-uf) with gates missing is blocked even at the push stage

passed 78, failed 0
### wrap-merge-gate (stage lines)
  [0;32mPASS[0m stage: default is merge with no ambient value
  [0;32mPASS[0m stage: ambient KIT_SHIP_GATE_STAGE=push cannot defer the merge gate
  [0;32mPASS[0m stage: ambient garbage cannot change it either
  [0;32mPASS[0m stage: an explicit 4th argument push is honored (draft land)
  [0;32mPASS[0m stage: an explicit 4th argument beats an ambient push
test-wrap-merge-gate: 45 passed, 0 FAILED
Verdict: PASS
```

Other suites touched by the docs cut and the stage split, run on the final tree: `test-lanes-data-core`, `test-gate-ledger-inherit`, `test-ship-gate-fail-closed`, `test-clean-room` all exit 0. The full `tests/run-all.sh --changed` run (184 suites) ended with no failing suite; the host-state guard flagged a log the live session itself wrote (`test-hooks` re-run alone does not create it).

## NEGATIVE CONTROL: merge check and notices

The suites on older code, then one mutant per throwaway copy of the tree.

```
Command: KIT_UNDER_TEST=<tree> bash tests/<suite>; mut.sh
Exit: 1
Output:
master's kit -> test-ship-gate-bypasses.sh: passed 379, failed 99
master's kit -> test-ship-gate-feature-push.sh: passed 17, failed 24
the version of the second review -> test-ship-gate-bypasses.sh: passed 253, failed 225
the version of the third review -> test-ship-gate-bypasses.sh: passed 566, failed 30
mutant built-api-path-ignored (lib/gate/merge-refs.sh) -> test-ship-gate-bypasses.sh: 13 failing | passed 583, failed 13
mutant default-branch-not-fetched (hooks/ship-gate.sh) -> test-ship-gate-bypasses.sh: 4 failing | passed 592, failed 4
mutant repo-flag-read-from-quoted-text (lib/gate/merge-refs.sh) -> test-ship-gate-bypasses.sh: 9 failing | passed 587, failed 9
mutant every-mention-is-inert (lib/gate/merge-refs.sh) -> test-ship-gate-bypasses.sh: 29 failing | passed 449, failed 29
mutant inert-list-read-at-head (lib/gate/proof-ledger.sh) -> test-ship-gate-feature-push.sh: 1 failing | passed 40, failed 1
mutant marker-read-in-the-checkout (hooks/ship-gate.sh) -> test-ship-gate-bypasses.sh: 2 failing | passed 476, failed 2
mutant merge-head-not-read (hooks/ship-gate.sh) -> test-ship-gate-bypasses.sh: 58 failing | passed 420, failed 58
mutant numberless-merge-always-read (lib/gate/merge-refs.sh) -> test-ship-gate-bypasses.sh: 8 failing | passed 470, failed 8
mutant proof-blocks-at-push (hooks/ship-gate.sh) -> test-ship-gate-feature-push.sh: 7 failing | passed 34, failed 7
mutant switch-read-in-the-checkout (hooks/ship-gate.sh) -> test-ship-gate-bypasses.sh: 1 failing | passed 477, failed 1
mutant unread-push-defers (hooks/ship-gate.sh) -> test-ship-gate-feature-push.sh: 12 failing | passed 29, failed 12
mutant unsure-merge-passes (hooks/ship-gate.sh) -> test-ship-gate-bypasses.sh: 34 failing | passed 444, failed 34
Result: RED as expected
```

## NEGATIVE CONTROL

```
Command: mutate the code under test, re-run the suite, restore the file
Exit: 1
Output:
mutant "reason minimum length removed" (gate-ledger.sh)          : 7 FAIL, passed 47 of 54
mutant "docs back in the full lane" (defaults/kit.toml)          : 5 FAIL, passed 49 of 54
mutant "stage default flipped to merge" (hooks/ship-gate.sh)     : 1 FAIL (the unset-env feature push now blocks), passed 53 of 54
mutant "stage allow-list removed" (hooks/ship-gate.sh)           : 5 FAIL (stage values bogus, PUSH, Push, merge1, "push " must fail closed as merge), passed 73 of 78
mutant "ambient stage read" (lib/wrap/wrap-common.sh)            : 4 FAIL in tests/test-wrap-merge-gate.sh (ambient push, ambient garbage, explicit arg), passed 41 of 45
mutant "no whitespace collapse, empty --phases = all" (gate-ledger.sh) : 11 FAIL (padded weak reasons, --phases "" "," " , " ",,"), passed 67 of 78
Verdict: RED, as expected
```

RED rows inside the suites, all passing on the real tree: short or empty reason refused (64) with nothing written; `--phases` naming a gate that already ran refused; a force push with gates missing exits 2 at the push stage; a push onto the default branch exits 2; `orca terminal send` and a pipe into a shell still engage; an old `docs` ledger row still reads through `show`, `progress`, `descent` and `check`; a project lane override that still lists `docs` is accepted.

## Rollback

Revert the commits and run `bash lib/codex/repin.sh`. Ledgers need no migration: `override-all` rows are ordinary override rows tagged `via=all`, and `docs` rows were never removed. To restore push-time blocking without a revert, run the hook with `KIT_SHIP_GATE_STAGE=merge`.

Final run on the tree as shipped:

Verdict: PASS
