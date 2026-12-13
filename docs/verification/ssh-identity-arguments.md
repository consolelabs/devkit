# SSH identity arguments and key disclosure

All commands in the fixtures are strings sent to the hooks. The tests use a temporary home and an empty file for symlink checks. No SSH client runs and no real keys are involved. A block requires an explicit guard reason. A runtime crash fails the test.

## Green run

```text
Command: env PATH="/bin:$PATH" nice -n 10 bash tests/test-ssh-identity.sh
Exit: 0
Output:
PASS direct remote reader (exit 0)
PASS adapter remote reader (exit 0)
PASS direct identity reused as payload (exit 2)
PASS adapter identity reused as payload (exit 2)
PASS direct stdin with identity (exit 2)
PASS adapter stdin with identity (exit 2)
PASS direct extract public key (exit 2)
PASS adapter extract public key (exit 2)
PASS direct remote same key (exit 2)
PASS adapter remote same key (exit 2)
PASS codex path replay
PASS agy path replay
PASS devin path replay
ssh identity: 183 passed, 0 failed
Command: env PATH="/opt/homebrew/bin:$PATH" nice -n 10 bash tests/test-ssh-identity.sh
Exit: 0
Output:
PASS direct remote reader (exit 0)
PASS adapter remote reader (exit 0)
PASS direct identity reused as payload (exit 2)
PASS adapter identity reused as payload (exit 2)
PASS direct stdin with identity (exit 2)
PASS adapter stdin with identity (exit 2)
PASS direct extract public key (exit 2)
PASS adapter extract public key (exit 2)
PASS direct remote same key (exit 2)
PASS adapter remote same key (exit 2)
PASS codex path replay
PASS agy path replay
PASS devin path replay
ssh identity: 183 passed, 0 failed
Command: bash lib/codex/repin.sh check
Exit: 0
Output:
repin: all pins fresh in hooks/codex-hooks.json
Verdict: PASS
```

## Negative controls

Run each mutation separately in a clean checkout with `bash lib/gate/negctl.sh "$PWD" "bash tests/test-ssh-identity.sh" "$mutation"`. Set `mutation` to the corresponding Mutation line below, excluding the label. The three changes disable identity handling, remove transfer detection and disconnect the adapter path check. The last control uses a harmless symlink name that only the path check can resolve.

```text
Command: bash tests/test-ssh-identity.sh
Exit: 0 (green before mutation)
Output:
  ssh identity: 183 passed, 0 failed
Mutation: perl -pi -e 's/if \(arg != "port" && identity\(val\)/if (0 \&\& identity(val)/' hooks/secrets-guard.sh
Changed: hooks/secrets-guard.sh
Exit: 1 (under mutation, RED expected)
Output:
  ssh identity: 138 passed, 45 failed
Verdict: RED
Restore: git checkout HEAD -- hooks/secrets-guard.sh
Exit: 0 (green after restore)
Verdict: PASS

Command: bash tests/test-ssh-identity.sh
Exit: 0 (green before mutation)
Output:
  ssh identity: 183 passed, 0 failed
Mutation: perl -pi -e 's/\|scp\|ssh-keygen/|ssh-keygen/' hooks/secrets-guard.sh
Changed: hooks/secrets-guard.sh
Exit: 1 (under mutation, RED expected)
Output:
  ssh identity: 166 passed, 17 failed
Verdict: RED
Restore: git checkout HEAD -- hooks/secrets-guard.sh
Exit: 0 (green after restore)
Verdict: PASS

Command: bash tests/test-ssh-identity.sh
Exit: 0 (green before mutation)
Output:
  ssh identity: 183 passed, 0 failed
Mutation: perl -pi -e 's/--check-paths/--no-paths/' hooks/anchor-root.sh
Changed: hooks/anchor-root.sh
Exit: 1 (under mutation, RED expected)
Output:
  FAIL codex path replay
  FAIL agy path replay
  FAIL devin path replay
  ssh identity: 180 passed, 3 failed
Verdict: RED
Restore: git checkout HEAD -- hooks/anchor-root.sh
Exit: 0 (green after restore)
Verdict: PASS
```

## Test plan coverage

T1 and T2 run through the same table of allowed and denied inputs. T3 uses the three runtime path replay checks. T4 checks the pinned entry scripts with the repository manifest.

## Rollback

Revert the hook changes and their checksum manifest together. The earlier false positives and missed transfers return. The tests changed no installed hooks or approvals.
