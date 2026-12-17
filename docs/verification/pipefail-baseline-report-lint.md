# Verification: pipefail-baseline-report-lint

Shell-only change to one baseline file. No visible surface.

## Cause

The small-producer baseline still held a temporary `lib/wrap/report-lint.sh 25` row. Its fix (PR 1333) is merged, so the file has no pipe sites left and the row is dead. The repokit harness sync (PR 1334) also added one `printf | grep -Eq` site in `scripts/check.sh`, which the tightened ratchet (PR 1335) counts. Each PR was green alone; together the lint fails on `scripts/check.sh:180`.

## Fix

- Drop the `lib/wrap/report-lint.sh` row and its comment.
- Add `scripts/check.sh 1`, a pre-existing synced-harness site, the same way `scripts/pr-shape.sh 5` is carried. This PR leaves `scripts/check.sh` untouched (it already differs from `.repokit/base` in a few local hunks; the `printf | grep -Eq` site is the same in both).

## Proof

```text
Command: bash tests/test-pipefail-sigpipe-lint.sh
Exit: 0
Output:
  test-pipefail-sigpipe-lint.sh: 13 passed, 0 failed
```

Negative control: the same command with the `scripts/check.sh` row removed. Master before this change fails the same way.

```text
Command: bash tests/test-pipefail-sigpipe-lint.sh   # scripts/check.sh row removed
Exit: 1
Output:
  scripts/check.sh:180: pipefail SIGPIPE risk (printf/echo | grep -q; use <<<, capture+case, or # pipefail-ok: <reason>)
  test-pipefail-sigpipe-lint.sh: 12 passed, 1 failed
```

Verdict: RED, as expected. The same lint passes on this branch.

## Risk

A baseline row only. Rollback: revert the commit.
