# Verification -- ship-gate-batch-override-and-cut-docs-gate

Three changes to the ship gate, from the 2026-12-17 profiling (7 of 7 hard-path PRs needed 12 hand overrides each, 0 bugs caught; `stats anomalies` flagged `gate=docs ran=780 caught_true=0 action=CUT`).

```
gate-ledger.sh override-all <rid> "<reason>"   one audited row per missing required gate, via=all, reason 10+ chars
hooks/ship-gate.sh  stage=push   (default, the PreToolUse hook)  ledger gaps print as a notice, the push goes through
hooks/ship-gate.sh  stage=merge  (wrap verbs, force push)        ledger gaps block, message names override-all
docs gate                        gone from normal, full, backfill; stays a known phase name; old rows parse
```

Still blocking at the push stage: a push onto a default branch, a force push, an unparsable or multi-ref push, a missing proof of done, a DO NOT SHIP review verdict. `lib/goal/mega-merge.sh` runs the same ledger rules directly and is unchanged.

## Green run

```
Command: bash tests/test-gate-override-all.sh; bash tests/test-ship-gate-quoted-text.sh; bash tests/test-wrap-merge-gate.sh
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
### quoted
not engaged: push words inside the quoted text of an inert command
  PASS orca orchestration worker-start --spec '...'
  PASS orca orchestration send --body "..."
  PASS grep for the words
  PASS rg for the words
  PASS echo of the words stays engaged (pinned in test-ship-gate-refs-block)
  PASS git commit message naming the words stays engaged (pinned in test-ship-gate-refs-block)
RED: still engaged (blocked, gates missing at the merge stage)
  PASS a real push
  PASS a push after the quoted text of an inert command
  PASS a push after an orca orchestration call
  PASS a real push with quoted arguments
  PASS a pipe into a shell keeps the text whole
  PASS grep output piped on keeps the text whole
  PASS orca terminal send types into a shell: engaged
  PASS bash -c with the words engaged
  PASS a command substitution inside the quoted text engages

passed 15, failed 0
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

## NEGATIVE CONTROL

```
Command: mutate the code under test, re-run the suite, restore the file
Exit: 1
Output:
mutant "reason minimum length removed" (gate-ledger.sh)          : 7 FAIL, passed 47 of 54
mutant "docs back in the full lane" (defaults/kit.toml)          : 5 FAIL, passed 49 of 54
mutant "stage default flipped to merge" (hooks/ship-gate.sh)     : 1 FAIL (the unset-env feature push now blocks), passed 53 of 54
mutant "quoted-text blanking removed" (hooks/ship-gate.sh)       : 3 FAIL in tests/test-ship-gate-quoted-text.sh (orca orchestration x2, grep)
mutant "no @@FORCE-LEASE marker" (lib/gate/push-refs.sh)         : 3 FAIL (quoted --force-with-lease, escaped --force-with-lease, quoted +refspec), passed 75 of 78
mutant "stage allow-list removed" (hooks/ship-gate.sh)           : 5 FAIL (stage values bogus, PUSH, Push, merge1, "push " must fail closed as merge), passed 73 of 78
mutant "ambient stage read" (lib/wrap/wrap-common.sh)            : 4 FAIL in tests/test-wrap-merge-gate.sh (ambient push, ambient garbage, explicit arg), passed 41 of 45
mutant "no whitespace collapse, empty --phases = all" (gate-ledger.sh) : 11 FAIL (padded weak reasons, --phases "" "," " , " ",,"), passed 67 of 78
Verdict: RED, as expected
```

RED rows inside the suites, all passing on the real tree: short or empty reason refused (64) with nothing written; `--phases` naming a gate that already ran refused; a force push with gates missing exits 2 at the push stage; a push onto the default branch exits 2; `orca terminal send` and a pipe into a shell still engage; an old `docs` ledger row still reads through `show`, `progress`, `descent` and `check`; a project lane override that still lists `docs` is accepted.

## Rollback

Revert the commits. Ledgers need no migration: `override-all` rows are ordinary override rows tagged `via=all`, and `docs` rows were never removed. To restore push-time blocking without a revert, run the hook with `KIT_SHIP_GATE_STAGE=merge`.
