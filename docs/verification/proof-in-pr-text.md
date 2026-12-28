# Verification: a proof of done in the text of the pull request

The whole proof stands in the text of the pull request. This short copy is here because `pr-shape` of `master` still asks for a file.

## Proof
Commit: eb69cb50ce82f40bb19dce02ed1e318a385158ab
Command: bash tests/test-ship-gate-proof-text.sh
Exit: 0
Output: passed 178, failed 0
Verdict: PASS

## Negative control: the hook and the ledger of master under the same cases
Command: bash tests/test-ship-gate-proof-text.sh
Exit: 1
Output: passed 68, failed 110
Verdict: RED
