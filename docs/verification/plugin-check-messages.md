# plugin-check wiring, id-scan rename, plain messages

`plugin-check wiring` flags hook scripts that do not exist and kit hooks wired twice. `bin/lint` becomes `bin/id-scan` with a shim. Five user-facing messages lead with a plain sentence and put code words last.

## Negative control

Each rewritten source file, restored to its old version in the working tree, turns its suite RED; the fixed file turns it green again.

```text
Command: git show origin/master:lib/wrap/report-lint.sh > lib/wrap/report-lint.sh && bash tests/test-wrap-report-lint.sh
Exit: 1
Output:
  FAIL the retired closure reads as no closure
  FAIL the retired closure message dropped the old jargon wording
  FAIL the finding names the missing closure
Verdict: RED, as expected

Command: git show origin/master:lib/classify/lane-classify.sh > lib/classify/lane-classify.sh && bash tests/test-lane-deescalate.sh
Exit: 1
Output:
  FAIL T1: fire opens with a plain sentence
  FAIL T1: fire tells the reader what to do in plain words
  FAIL T1: old wording is gone
Verdict: RED, as expected

Command: git show origin/master:lib/classify/lane-classify.sh > lib/classify/lane-classify.sh && bash tests/test-lane-escalation.sh
Exit: 1
Output:
  FAIL AC6: the downgrade warning opens with a plain sentence
  FAIL AC6: the downgrade warning puts the code last, in parentheses
  FAIL AC6: old downgrade wording is gone
Verdict: RED, as expected

```

## Green run

```text
Command: bash tests/test-plugin-check-wiring.sh
Exit: 0
Output:
test-plugin-check-wiring: all 12 passed

Command: bash tests/test-lint-scattered-ids.sh
Exit: 0
Output:
test-lint-scattered-ids: all 13 passed

Command: bash tests/test-lane-deescalate.sh
Exit: 0
Output:
=== 25/25 passed, 0 failed ===

Command: bash tests/test-lane-escalation.sh
Exit: 0
Output:
=== 27/27 passed, 0 failed ===

Command: bash tests/test-wrap-report-lint.sh
Exit: 0
Output:
test-wrap-report-lint: all 202 passed

Command: bash tests/test-bin-forwarders.sh
Exit: 0
Output:
test-bin-forwarders: all 48 passed, 0 skipped

Command: bin/test-affected --base origin/master
Exit: 0
Output:
test-affected: 28 selected, 28 pass, 0 cached, 0 fail, 0 timeout, 0 uncovered
Verdict: PASS
```
