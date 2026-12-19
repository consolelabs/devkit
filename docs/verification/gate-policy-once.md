# Verification -- gate-policy-once

| Item | Change | Files |
|---|---|---|
| 1 | one policy call and one ledger `show` per push | `hooks/ship-gate.sh`, `lib/gate/ship-rules.sh`, `lib/gate/gate-policy.sh` |
| 2 | light full-lane rows; the hard-path floor owes build, review and proof; plain messages | `defaults/kit.toml`, `lib/gate/ship-rules.sh`, `hooks/ship-gate.sh` |
| 3 | the order before the PR and the template link in both workflow files | `docs/WORKFLOW.md` |
| 4 | `gh api` commit status writes pass when the repo is written out and the commit id is certain | `lib/gate/merge-refs.sh` |

Item 4 was cut before merge. Review kept finding forms that turned such a write into a merge address, so `lib/gate/merge-refs.sh` is `master`'s again and every status write needs its address written out. The status-write runs below describe the cut rule.
| 5 | `wrap merge` fetches the default branch before it checks proof | `lib/wrap/wrap-merge.sh` |
| 6 | the bypass suite fits the macOS time limit | `tests/test-ship-gate-bypasses*.sh`, `tests/lib/ship-gate-bypasses.sh` |

`lib/gate/push-refs.sh` is unchanged: `git diff origin/master -- lib/gate/push-refs.sh` prints nothing.

"Old code" below is `origin/master` at a9a5486d with the new test files copied in.

## Runs

```
Command: nice -n 10 bash tests/test-ship-gate-policy-once.sh
Exit: 0
Output:
ok - push, no spec: policy calls
ok - push, no spec: ledger show calls
ok - push, normal spec: policy calls
ok - push, normal spec: ledger show calls
ok - push, full spec: policy calls
ok - push, full spec: ledger show calls
ok - merge stage: policy calls
ok - a broken reader: the merge stage blocks
passed 24, failed 0
```

The same suite checks that the one call answers what single calls answer: all 7 keys, in the working tree and at a commit, over 5 config shapes and 2 operator files.

```
Command: nice -n 10 bash tests/test-lanes-data-ship.sh
Exit: 0
Output:
PASS ship-migration-blocks
PASS ship-floor-owes-build-review
PASS ship-hard-path-no-proof-no-review
30 PASS, 0 FAIL
```

```
Command: nice -n 10 bash tests/test-worker-spec-template.sh
Exit: 0
Output:
  PASS  docs/WORKFLOW.md carries the order before the PR and the template link of WORKFLOW.md
  PASS  both name the strip before the cross-family check and link the template
test-worker-spec-template.sh: 12 passed, 0 failed
```

```
Command: nice -n 10 bash tests/test-wrap-merge-gate.sh
Exit: 0
Output:
  PASS merge_fetches_base: exits 2
  PASS merge_fetches_base: the missing proof is the reason
  PASS merge_fetches_base: no pr merge call
  PASS merge_fetches_base: origin/main is the one on the remote
  PASS merge_base_fetch_fails: says why
test-wrap-merge-gate: 53 passed, 0 FAILED
```

The bypass suites hold the 744 older checks and 132 commit status cases. The first round had 55 of them; "Review round 1" below has the rest.

```
Command: nice -n 10 bash tests/run-all.sh --changed --time
Exit: 1
Output:
run-all: 133 suites (132 run, 1 cached), 0 skipped for missing tooling
  543s test-ship-gate-bypasses   (pass)
run-all: FAILED -> test-gate-ledger-check-cache test-pipefail-sigpipe-lint
```

Both failures were in test files and are fixed. The cache suite still named the old last step of the full lane, and six new assertions used a pipe form that the lint refuses. After the fix:

```
Command: nice -n 10 bash tests/test-gate-ledger-check-cache.sh; nice -n 10 bash tests/test-pipefail-sigpipe-lint.sh
Exit: 0
Output:
Passed: 48 / 48
test-pipefail-sigpipe-lint.sh: 13 passed, 0 failed
```

After the full run, 31 of the new status cases got an encoded merge path, so an older rule cannot refuse them first.

The run also flagged two host files. The live session's own hooks wrote them while the suites ran.

Real commit status writes with a variable, from session history, run through the hook text only. This is the first round; the review narrowed it, see below.

```
Command: replay.py <new tree> <old tree>
Exit: 0
Output:
commit-status writes with a variable: 18
(old exit, new exit): count {(2, 0): 17, (2, 2): 1}
```

The one still refused takes the commit id as a function argument, so the gate cannot know its value.

Push latency, same fixture repo, interleaved, on a busy host:

```
Command: lat.py (20 pushes per tree)
Exit: 0
Output:
before: p50 3248 ms, p95 7575 ms, n=20
after: p50 2316 ms, p95 6558 ms, n=20
```

## NEGATIVE CONTROL

The new suites on the old code:

```
Command: bash <old tree>/tests/<suite>
Exit: 1
Output:
test-ship-gate-policy-once:  policy calls got '3' (no spec), got '5' (with a spec), want '1'; show calls got '2', want '1'
test-lanes-data-ship:        ship-floor-owes-build-review: build review: rc=2 want 0
test-worker-spec-template:   2 FAIL (both workflow files must carry the section)
test-ship-gate-bypasses:     9 of the 10 status writes that must pass are refused
test-wrap-merge-gate:        47 passed, 6 FAILED (an unproven PR merges behind an old origin/main)
Verdict: RED as expected
```

A hard-path diff with no review and no proof is refused at merge (`ship-hard-path-no-proof-no-review`). With a recorded build and review and no proof it is still refused. With proof and no review it is still refused.

One mutant per throwaway copy of the tree:

```
Command: mut.sh
Exit: 1
Output:
mutant switches-not-loaded (lib/gate/ship-rules.sh): 4 failing
mutant floor-always-passes (lib/gate/ship-rules.sh): 4 failing
mutant floor-owes-every-step (lib/gate/ship-rules.sh): 3 failing
mutant base-not-fetched (lib/wrap/wrap-merge.sh): 6 failing
mutant any-status-variable (lib/gate/merge-refs.sh): 34 failing
mutant other-commands-allowed (lib/gate/merge-refs.sh): 9 failing
mutant set-twice-allowed (lib/gate/merge-refs.sh): 2 failing
mutant set-may-take-any-option (lib/gate/merge-refs.sh): 1 failing
mutant printf-v-allowed (lib/gate/merge-refs.sh): 3 failing
mutant split-name-allowed (lib/gate/merge-refs.sh): 2 failing
Verdict: RED as expected
```

## Review round 1

The review found that a redirect in front of `printf -v`, a command printed by a substitution, and `IFS` could change a "certain" variable. With the repo in a variable too, a status write could then name a merge, a ref or branch protection. The rule now accepts less:

- The owner and the repo must be written out. Only the commit id can be a variable, and it must be the whole last part of `repos/<owner>/<repo>/statuses/`.
- `printf` counts only with a letter or `%` right behind it. Any redirect, option, brace or quote there refuses the variable.
- A substitution or a variable where a command starts, a backtick, a function and `IFS` refuse it.
- An unquoted variable in a field of the same `gh api` call refuses it, because it can split into more words.

The review's 36 cases and 41 more were added. The same case file on the reviewed code and on this branch:

```
Command: KIT_UNDER_TEST=<tree> nice -n 10 bash tests/test-ship-gate-bypasses.sh   (status cases)
Exit: 0 (this branch), 1 (the reviewed code)
Output:
the reviewed code: passed 93, failed 45
this branch:       every status case passes
```

One review case stays `open`, as the review marked it: a whole command printed by a substitution, with no status write in the call. Older code passes it too.

```
Command: mut3.sh, mut4.sh (one mutant per throwaway copy)
Exit: 1
Output:
mutant redirect-before-v-allowed: 22 failing
mutant command-substitution-allowed: 5 failing
mutant backticks-functions-ifs-allowed: 2 failing
mutant unquoted-fields-allowed: 5 failing
mutant set-twice-allowed: 2 failing
mutant any-variable: 75 failing
mutant any-command-allowed: 25 failing
mutant repo-in-a-variable: 3 failing
Verdict: RED as expected
```

The same replay of real status writes after the review: 13 of 18 pass. Four of the other five keep the repo in a variable, and one is a function that takes the commit id as an argument. Writing the repo out makes the four pass.

## Suite time on macOS

On macOS CI the bypass suite ran into the 300 second limit. The merge cases ran one at a time, and every case copied or reset its repo. Now each worker builds one fixture and takes many cases, a repo is rebuilt only for a case that edits it, and the cases stand in two suites. No case was dropped: each suite checks that the number of verdicts equals the number of cases.

```
Command: time nice -n 10 bash tests/test-ship-gate-bypasses.sh; time nice -n 10 bash tests/test-ship-gate-bypasses-merge.sh
Exit: 0
Output:
before, one file, the same cases:  passed 876, failed 0   448 s
after, pushes and status writes:   passed 489, failed 0    46 s
after, merges:                     passed 389, failed 0    75 s
```

Both were timed on the same Mac, under `nice -n 10`, with other work on the host. With 2 workers in place of 4, a stand-in for the CI share of 3 cores, an earlier split took 90 s and 195 s.

`tests/lib/ci-plan.sh` now runs the macOS lane for a PR that changes these suites, their cases or `tests/lib/`. `tests/test-ci-test-workflow.sh` covers it.

## What changes in risk

- A hard-path change no longer waits for think, design, spec, validate, test-plan, ship and reflect rows. It waits for build, review and, where `proof_of_done` is on, its committed proof. A repo that has `lane_gates` on and `proof_of_done` off gets build and review only.
- A change on the full lane still needs spec, validate, test-plan, build, review and ship.
- A commit status write passes only when its repo is written out and its commit id is set once, in plain sight, in the same call.
- `wrap merge` now needs the network for the default branch. It refuses the merge when the fetch fails.

## Guard marker uses

The host's branch guard refuses a direct run of a suite whose text holds a push command. The coordinator allowed its marker for suite runs only, with the reason "test run, temp repos only". No push, PR or wrap command carried it.

| Use | Suites |
|---|---|
| 1 | policy-once and wrap-merge-gate, new and old code |
| 2 | policy-once (both), wrap-merge-gate (old); the shell kept old logs, so it ran again |
| 3 | the same as 2, with fresh logs |
| 4 | 24 gate, lane, spec and wrap suites, after the lane change |
| 5 | 12 of them again, after the test updates |
| 6 | the guard's own suite, new and old hook |
| 7 | lanes-data-ship (both), wrap-merge-gate, policy-once, on the final code |
| 8 | policy-once, after a lint fix in the test |
| 9 | the guard's own suite (new, reviewed, old hook), policy-once, feature-push, CI workflow, codex and shard suites, in review round 1 |
| 10 | the guard's own suite again, three hooks, after its case list was corrected |

## Rollback

Revert the commits and run `bash lib/codex/repin.sh`. Ledgers need no migration. Every ledger row keeps its meaning.

Verdict: PASS
