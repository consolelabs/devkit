# SSH identity arguments and key disclosure

All commands in the fixtures are strings sent to the hooks. The tests use a temporary home and an empty file for symlink checks. No SSH client runs and no real keys are involved. Each of the 187 fixture rows runs on the direct path and through the Codex, Devin and Antigravity adapters, plus three runtime path replays. A block requires an explicit guard reason. A runtime crash fails the test.

## Green run

```text
Command: env PATH="/bin:$PATH" bash tests/test-ssh-identity.sh
Exit: 0
Output:
GNU bash, version 3.2.57(1)-release (arm64-apple-darwin26)
PASS codex path replay
PASS agy path replay
PASS devin path replay
ssh identity: 751 passed, 0 failed
Command: env PATH="/opt/homebrew/bin:$PATH" bash tests/test-ssh-identity.sh
Exit: 0
Output:
GNU bash, version 5.3.20(1)-release (aarch64-apple-darwin27.0.0)
ssh identity: 751 passed, 0 failed
Command: bash tests/test-ssh-identity.sh, with awk linked to gawk, then to mawk
Exit: 0
Output:
gawk: ssh identity: 751 passed, 0 failed
mawk: ssh identity: 751 passed, 0 failed
Command: bash lib/codex/repin.sh check
Exit: 0
Output:
repin: all pins fresh in hooks/codex-hooks.json
Command: bash tests/<suite>.sh, under /bin (Bash 3.2.57) and /opt/homebrew/bin (Bash 5.3.20)
Exit: 0 for every suite on both
Output:
  test-hooks: All tests passed.
  test-codex-hooks: 117 passed, 0 failed
  test-codex-manifest: Results: 8 passed, 0 failed
  test-entry: Results: 81 passed, 0 failed
  test-hook-anchor: Results: 9 passed, 0 failed
  test-hook-log-dir: hook-log-dir: 24 passed, 0 failed
  test-settings-parity: 4 passed, 0 failed
  test-install-modules: 67 passed, 0 failed
  test-kit-contract: 34 passed, 0 failed
  test-meta-plugin-hooks, test-meta-hard-claims, test-bash32-parse: exit 0
Verdict: PASS
```

## Negative controls

Each control ran with `bash lib/gate/negctl.sh "$PWD" "bash tests/test-ssh-identity.sh" "$mutation"` on a clean tree at 646a76d6, with `mutation` set to the Mutation line. Every control was green before (751 passed, 0 failed), red under the mutation, and green after `git checkout HEAD --` restored the file. The third control uses a harmless symlink name that only the adapter path check can resolve. The last control runs the fixtures against the hook as it was when the fifth independent review approved it, 711b649a.

```text
Mutation: perl -pi -e 's/if \(arg != "port" && identity\(val\)/if (0 \&\& identity(val)/' hooks/secrets-guard.sh
Exit: 1 (under mutation, RED expected)
Output:
  ssh identity: 655 passed, 96 failed
Verdict: RED, restored green

Mutation: perl -pi -e 's/\|scp\|ssh-keygen/|ssh-keygen/' hooks/secrets-guard.sh
Exit: 1 (under mutation, RED expected)
Output:
  ssh identity: 720 passed, 31 failed
Verdict: RED, restored green

Mutation: perl -pi -e 's/--check-paths/--no-paths/' hooks/anchor-root.sh
Exit: 1 (under mutation, RED expected)
Output:
  FAIL codex path replay
  FAIL agy path replay
  FAIL devin path replay
  ssh identity: 748 passed, 3 failed
Verdict: RED, restored green

Mutation: perl -pi -e 's/walk\(text, "", 1\)/walk(text, "", 0)/' hooks/secrets-guard.sh
Exit: 1 (under mutation, RED expected)
Output:
  ssh identity: 735 passed, 16 failed
Verdict: RED, restored green

Mutation: perl -pi -e 's/STOP-1\)\),depth\+1,0\)/STOP-1)),depth+1,1)/' hooks/secrets-guard.sh
Exit: 1 (under mutation, RED expected)
Output:
  ssh identity: 743 passed, 8 failed
Verdict: RED, restored green

Mutation: perl -pi -e 's/inert && PLAIN && verb/inert \&\& verb/' hooks/secrets-guard.sh
Exit: 1 (under mutation, RED expected)
Output:
  ssh identity: 723 passed, 28 failed
Verdict: RED, restored green

Mutation: perl -pi -e 's/if \(other \|\|/if (0 \&\& other ||/' hooks/secrets-guard.sh
Exit: 1 (under mutation, RED expected)
Output:
  ssh identity: 723 passed, 28 failed
Verdict: RED, restored green

Mutation: git show 711b649a:hooks/secrets-guard.sh > hooks/secrets-guard.sh
Exit: 1 (under mutation, RED expected)
Output:
  ssh identity: 739 passed, 12 failed
Verdict: RED, restored green
```

The controls disable, in order: identity handling, transfer detection, the adapter path check, the split of ssh arguments at the first local operator, the rule that remote text drops no literals, the one-line rule for print literals, and the rule that other lines keep document bodies visible.

Each independent review left a revision that fails the rows added for it, on all four paths. The hook at the first review, 841e007e, failed 98 checks. The second, 5ba93904, failed 64. The third, 53f86d22, failed 52. The fourth, edd98564, failed 32. The fifth approved 711b649a with nits only. It fails 12 checks: the three rows added for those nits. The split of ssh arguments was removed after the second review and restored after the third, when a quoted local argument showed it was still needed.

## Test plan coverage

T1 and T2 run through the same table of allowed and denied inputs on all four paths. T3 uses the three runtime path replay checks. T4 checks the pinned entry scripts with the repository manifest.

## Rollback

Revert the hook changes and their checksum manifest together. The earlier false positives and missed transfers return. The tests changed no installed hooks or approvals.
