# Verification: a proof of done in the text of the pull request

The same text stands in the pull request, which is the new way. This file is here because the check `pr-shape` of `master` still asks for one.

## Proof
Commit: 3330f6ed3e71962633ca25834de931715dc39863

The new cases, each with its negative control (94 checks):

```
Command: bash tests/test-ship-gate-proof-text.sh
Exit: 0
Output:
passed 94, failed 0
Verdict: PASS
```

The same suite 30 times, three at a time, beside 30 runs of the changed part of `test-wrap-land.sh` on the same 4 cores:

```
Command: bash thirty.sh   (three loops of ten runs at once, exit codes counted with sort | uniq -c)
Exit: 0
Output:
     30 0
Verdict: PASS
```

The hook suite and the structure suite:

```
Command: bash tests/test-hooks.sh && bash tests/test-meta.sh
Exit: 0
Output:
tests/test-hooks.sh: Passed: 806 / 806
tests/test-meta.sh:  Passed: 850 / 850
Verdict: PASS
```

The time of the gate for a push with nothing to say, median of 21 runs, master and this change in turns:

```
Command: bash time.sh   (a loop around the hook with a fixture repo, one push command on stdin)
Exit: 0
Output:
feat/doc: before 707 ms, after 723 ms (median of 21)
feat/x: before 744 ms, after 765 ms (median of 21)
Verdict: PASS
```

## Negative control: the hook and the ledger of master under the new cases

55 of the 94 checks go red. The other 39 are the texts that must not count, which both refuse, and the parser.

```
Command: bash tests/test-ship-gate-proof-text.sh
Exit: 0 (green before mutation)
Output:
  ok - -b in double quotes
  ok - the file wins, as in gh
  ok - a variable is not a text
  ok - a variable in single quotes is
  ok - standard input is not read
  ok - a pipe is not read
  ok - an echo of the command is not one
  ok - nor one in a comment
  
  passed 94, failed 0

Mutation: git checkout -q origin/master -- hooks/ship-gate.sh lib/gate/proof-ledger.sh
Changed: hooks/ship-gate.sh, lib/gate/proof-ledger.sh
Exit: 1 (under mutation, RED expected)
Output:
  ok - -b in double quotes
  ok - the file wins, as in gh
  ok - a variable is not a text
  ok - a variable in single quotes is
  ok - standard input is not read
  ok - a pipe is not read
  ok - an echo of the command is not one
  ok - nor one in a comment
  
  passed 39, failed 55

Restore: git checkout HEAD -- hooks/ship-gate.sh lib/gate/proof-ledger.sh
Exit: 0 (green after restore)
Verdict: PASS
```

Verdict: RED, as expected. The `PASS` above is the word of `negctl.sh` for a control that went red and came back.

## Not proven

- Real bash 3.2 and a BSD awk: the macOS job of the CI is the first run there.
- The other half of the pair, Repokit, was not visible from here. Both must use the same key, `[docs.proof] store`.
