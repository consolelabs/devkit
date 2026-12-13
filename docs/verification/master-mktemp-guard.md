# Master mktemp guard fix

Four test lines broke `tests/test-mktemp-template-guard.sh` G1 on master after two merges. They now carry an explicit template and an accepted exit guard. The guard is unchanged.

## Negative control

The four old lines, restored in the working tree, fail G1.

```text
Command: git diff origin/master HEAD -- tests | git apply -R && bash tests/test-mktemp-template-guard.sh
Exit: 1
Output:
  FAIL violations:
R1 tests/test-ssh-identity.sh:5: tmp=$(mktemp -d) || exit 1
R3 tests/test-state-legacy-ledger.sh:23: H="$(mktemp -d "$T/h.XXXXXX")"; S="$H/state"; OLD="$S/dwarves-kit/logs"; NEW="$S/devkit/logs"
R3 tests/test-state-legacy-ledger.sh:83: H="$(mktemp -d "$T/h.XXXXXX")"; S="$H/state"; mkdir -p "$H/none"
R3 tests/test-state-legacy-ledger.sh:92: H="$(mktemp -d "$T/h.XXXXXX")"; S="$H/state"
Verdict: RED, as expected
```

## Green run

```text
Command: bash tests/test-mktemp-template-guard.sh
Exit: 0
Output:
  PASS scanned 920 files
  PASS no violations
=== 11 passed, 0 failed ===
Command: bash tests/test-ssh-identity.sh
Exit: 0
Output:
ssh identity: 751 passed, 0 failed
Command: bash tests/test-state-legacy-ledger.sh
Exit: 0
Output:
pass=75 fail=0
Command: bash tests/test-proof-verdict-hint.sh
Exit: 0
Output:
ALL PASS (10/10)
Command: for s in $(bash tests/run-all.sh --shard 5/5 --list); do bash "$s"; done
Exit: 0 for all six
Output:
test-board-registry-env: all 13 passed
test-desc-parity.sh: 5 passed, 0 failed
test-locale-temp-env-lint.sh: 5 passed, 0 failed
test-no-scattered-ids: all 9 passed
operator-pin: 4 passed, 0 failed
pass=75 fail=0
Verdict: PASS
```
