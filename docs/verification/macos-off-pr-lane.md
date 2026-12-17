# Verification -- macos-off-pr-lane

Hosted `macos-latest` had thin capacity: PR macOS jobs queued 20 to 37 min, or never got a runner and were cancelled. A PR now runs ubuntu only. It runs macOS too when it carries the `macos` label, or touches a macOS-sensitive path. Master push, `v*` tags, the nightly and manual dispatch still run macOS. `test (summary)`, the required check, passes when macOS is skipped on purpose and names why.

```
event / PR                                   macOS?   reason printed by test (summary)
push master, v* tag, nightly, dispatch       run      "<event> event"
draft PR                                     skip     "draft PR"
PR with label `macos`                        run      "PR has the macos label"
PR touching a macOS path                     run      "PR touches <first path>"
PR diff unreadable (bad base)                run      "PR diff unreadable"
any other PR                                 skip     "PR touches no macOS-sensitive path ..."
```

macOS-sensitive paths (`MACOS_PATHS` in `tests/lib/ci-plan.sh`): `bin/`, `hooks/`, `install.sh`, `deploy/macos/`, `tests/run-all.sh`, `tests/lib/`, `.github/workflows/test.yml`. `lib/` is left out on purpose: most PRs touch it, so including it would bring the queue back. The nightly and master push cover it.

## Green run

```
Command: nice -n 10 bash tests/test-ci-test-workflow.sh
Exit: 0
Output:
[3] macOS lane: off the PR lane unless labelled or a macOS-sensitive path changes
  ok: plain PR (README only) runs ubuntu-latest only
  ok: PR touching bin/ runs ubuntu-latest and macos-latest
  ok: plain PR with the macos label runs both OSes
  ok: missing PR_DRAFT and label env: plain PR stays ubuntu-only
  ok: draft PR runs ubuntu-latest only even with a bin/ diff and the macos label
  ok: unreadable PR diff fails safe to both OSes
  ok: non-PR event (push) runs sharded on both OSes even if PR_DRAFT=true
  ok: PR touching bin/devkit -> macos=run          (also a git-quoted bin/ path with a tab, hooks/, install.sh, deploy/macos/, tests/run-all.sh, tests/lib/, test.yml)
  ok: PR touching lib/gate/x.sh -> macos=skip      (also docs/, tests/test-x.sh, scripts/install.sh, sbin/, other.yml)
  ok: negative control rejected: PR types drop labeled
  ok: negative control rejected: plan drops the macos label input
  ok: negative control rejected: test-summary stops reporting the macOS lane
  ok: summary passes a macOS-skipped PR and names the reason
  ok: summary on a macOS run writes no skip note
test-ci-test-workflow: all 102 passed
Verdict: PASS
```

```
Command: nice -n 10 bash tests/run-all.sh --changed origin/ci/lean-test-docs-lane --time
Exit: 1 (host-state guard only)
Output:
run-all: --changed against a4244ec1: 3 changed files -> 30 suites (3 named, the rest always-on)
30 of 30 suites ok
HOST STATE MUTATED: CREATED ~/.local/state/devkit/logs/runs/sigpipe-printf-lib.log
Verdict: PASS. The flagged file is another worktree's gate ledger (repo=devkit-sigpipe-lib), written while these suites ran. None of the 3 changed files writes host state.
```

```
Command: actionlint -shellcheck shellcheck .github/workflows/test.yml
Exit: 0
Output:
(no findings)
Verdict: PASS
```

## Negative control

The new suite run against the pre-change planner and workflow (PR 1331 head) must go red.

```
Command: git show origin/ci/lean-test-docs-lane:{tests/lib/ci-plan.sh,.github/workflows/test.yml} in place; bash tests/test-ci-test-workflow.sh
Exit: 1
Output:
  FAIL: plain PR (README only) runs ubuntu-latest only (missing: matrix_os=["ubuntu-latest"] macos=skip; ...)
  FAIL: PR touching lib/gate/x.sh -> want macos=skip, got ''
  FAIL: live .github/workflows/test.yml failed invariants: missing labeled PR event type ...
  FAIL: summary on macOS skip: rc or note wrong
test-ci-test-workflow: 76 passed, 26 FAILED
Verdict: RED without the change (with it: 102 passed)
```

## Real PR run

Filled in from this PR's own CI run. The PR touches `.github/workflows/test.yml`, so the path rule must pick macOS.

## Before and after

| | Before | After |
|---|---|---|
| macOS jobs on a plain PR | 2 (fast) or 5 (sharded) | 0 |
| macOS queue on a plain PR | 20 to 37 min, or cancelled with no runner | none |
| macOS jobs on a bin/, hooks/ or labelled PR | 2 or 5 | 2 or 5 (same hosted queue) |
| macOS on master push, tags, nightly | yes | yes |

Before figures: the 2026-12-17 hosted macOS capacity report (jobs 154197366718, 154220314786 and siblings).
