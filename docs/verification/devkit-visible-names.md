| Check | Observed result |
|---|---|
| Fresh adoption | One `## Operating layer (devkit)` heading. The pointer, workflow and proof marker use devkit. |
| Legacy refresh | One replacement at the original position. The full file matches the expected bytes, including the footer without a final newline. |
| Second refresh | The loader remains byte-identical. |
| Negative control | Skipping blocks with the old heading fails only after fresh adoption passes. Restoring the script returns green. |

The loader below came from running `bash lib/adopt.sh --refresh` on a marked legacy block between two local sections. Pandoc rendered the result and `bin/proof-capture run page` captured it. The file comparison checks the bytes that the image cannot show.

![Refreshed devkit heading between project rules and local notes](devkit-visible-names.png)

## Negative control

The loader matches the surrounding `kit:adopt` markers regardless of the heading. The mutation excludes the legacy heading from that match. Run on a clean checkout with `bash lib/gate/negctl.sh . 'bash tests/test-adopt-heading.sh' "$mutation"`, setting `mutation` to the command below.

```text
Command: bash tests/test-adopt-heading.sh
Exit: 0 (green before mutation)
Output:
  ok - fresh adopt uses devkit
  ok - legacy refresh replaces one heading in place
  ok - devkit refresh is byte-identical

Mutation: perl -pi -e 's/; then/ \&\& ! grep -Fxq "## Operating layer (dwarves-kit)" "\$block_target"; then/ if /^elif .*REFRESH.*then$/' lib/adopt.sh
Changed: lib/adopt.sh
Exit: 1 (under mutation, RED expected)
Output:
  ok - fresh adopt uses devkit
  FAIL: legacy refresh must replace one heading in place
Verdict: RED, as expected

Restore: git checkout HEAD -- lib/adopt.sh
Exit: 0 (green after restore)
Verdict: PASS
```

## Regression checks

Both Bash 3.2.57 and 5.3.20 parsed all four changed scripts and ran the heading test. The hook suite expects a color terminal. The first run inherited `NO_COLOR=1` and failed the terminal assertion. With that setting unset, the same assertion passed on both shells.

```text
Command: PATH="/bin:/usr/bin:$PATH" /bin/bash tests/test-adopt.sh
Exit: 0
Output:
PASS=100 FAIL=0

Command: /bin/bash tests/test-meta-contract.sh
Exit: 0
Output:
Passed: 44 / 44
All meta tests passed.

Command: env -u NO_COLOR /bin/bash tests/test-hooks.sh
Exit: 0
Output:
Passed: 843 / 843
All tests passed.

Command: bash lib/registry/feature-registry.sh check
Exit: 0
Output:
feature-registry: docs/reference/FEATURES.md is fresh
```

## Runner findings and rechecks

The local runner passed all 129 suites on rerun. The CI guard also required an explicit temporary directory template in the new test. The heading test passed again on both shells after that fix. The contributor contract caught a stale Cursor mirror. Regenerating its body and digest from AGENTS.md fixed it. The installer suite saw the host settings checksum change during the run. It passed again with an isolated home and with the original home. The installer is unchanged.

```text
Command: env -u NO_COLOR bash tests/run-all.sh --changed origin/master --time
Exit: 0
Output:
run-all: all 129 suites passed, 0 skipped for missing tooling

Command: bash tests/test-mktemp-template-guard.sh
Exit: 0
Output:
=== 11 passed, 0 failed ===

Command: env -u NO_COLOR bash tests/test-contributor-contract.sh
Exit: 0
Output:
=== contributor-contract: 16 passed, 0 failed ===

Command: env -u NO_COLOR bash tests/test-install-state-machine.sh
Exit: 0
Output:
ok - the real settings.json is untouched
---
PASS=79 FAIL=0
```

## Rollback

Revert the PR. Restore any refreshed consumer files from the commit before adoption. No installer or runtime data migration is involved.
