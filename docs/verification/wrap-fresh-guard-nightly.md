# Verification: wrap-fresh-guard-nightly

Nightly regression on the Mac mini failed three nights running (04:42 ICT). Two causes:

1. `test-wrap-fresh-guard`: the negative control counted 22 false deletions, not 20. The labeled
   fixture held its two live-holder processes open for 120 s. The suite takes 100-200 s in a
   four-wide run, so the holders were gone before the negative control and `live-holder` and
   `idle-live` flipped to deletions too. Standalone the suite ends near 120 s, which hid it.
   Fix: holders last 300 s (the run-all per-suite ceiling).
2. `test-wrap-apply`: logged runs take 170-255 s against a 236 s ceiling, with no slow section
   (107 sections, none over 11 s). Fix: ceiling 510 s (2 x the worst clean sample).

## Green run

```text
Command: bash tests/run-all.sh --only test-wrap   (33 suites, four at a time, host load 17.81)
Exit: 0
Output:
test-wrap-apply                                ok
test-wrap-fresh-guard                          ok
run-all: all 33 suites passed, 0 skipped for missing tooling
suite-times.tsv: test-wrap-apply 203 s, test-wrap-fresh-guard 117 s

Command: bash tests/test-wrap-fresh-guard.sh
Exit: 0
Output: test-wrap-fresh-guard: all 77 passed

Command: bash tests/test-wrap-apply.sh   (stamped per section, host load 12)
Exit: 0
Output: wall=222s rc=0 ; test-wrap-apply: all 469 passed
```

## Negative control

The failure only shows once the fixture is older than the holder lifetime, so the control ages
the fixture 130 s, then runs the suite's own negative-control kit (guard reverted) in both modes.

```text
Command: negctl with the OLD holders (sleep 120), fixture aged 130 s, apply and sweep modes
Exit: 0
Output:
holders alive: no / no
apply: false_deletions=22 (extra: live-holder, idle-live)
sweep: false_deletions=22
Verdict: RED (the suite asserts 20)

Command: same control with the NEW holders (300 s), fixture aged 130 s
Exit: 0
Output:
holders alive: yes / yes
apply: false_deletions=20
sweep: false_deletions=20
Verdict: GREEN
```

The guard itself stays under test: with `_branch_never_committed` reverted the suite's own
negative control scores 20 false deletions in apply and sweep, and the scorer exits non-zero:
12 fresh cases, `husk-moved` and `husk-deep` (two label rows each), `husk-held`, `husk-expired`,
`idle-young`, `child-fresh`.

## Known flake, unrelated

`test-run-all-timeout` failed once in a default `run-all` at host load near 30. It passes alone
(16/16) and twice more through `run-all --only test-run-all-timeout`. This branch does not touch
`run-all.sh`, that suite, or any file it reads.
