# Verification: prove-runner-goal-claim-pilot

Headless shell library and config change (`feat/prove-runner-goal-claim-pilot`, off `origin/master` `915298b7`): no visible surface. Advisory only: no hook, no gate and no `lib/gate/` file reads the new runner.

## Step 0: the pilot target still reproduced on master

Two git worktrees, one shared registry, one slug, on `origin/master` (`915298b7`). The second worktree's claim skipped itself in the overlap scan (same slug) and `mv -f` replaced the first worktree's record.

```text
Command: (cd A && goal-registry.sh claim shared full 'lib/a/*'); (cd B && goal-registry.sh claim shared full 'lib/b/*'); cat <registry>/shared.goal
Output:
CLAIMED shared (lane=full)
rc=0
CLAIMED shared (lane=full)
rc=0
slug=shared
lane=full
branch=wt-b
worktree=<sandbox>/step0/b
touches=lib/b/*
Result: both sessions were told CLAIMED; the record now names worktree B (takeover of A's claim)
```

Fix: `reg_claim` refuses, under `.claim.lock`, a live `<slug>.goal` whose `worktree=` is another worktree (the one-writer-per-record contract in SPEC-036). A re-claim from the owning worktree still works; `release <slug>` clears a dead session's claim. After the fix, the same commands print `REFUSED: goal 'shared' is already claimed from worktree '<sandbox>/step0/a'` with exit 1, and a re-claim from A prints `CLAIMED` with exit 0.

## The model found the same bug

`models/goal-claim.qnt` (54 lines) with its guard line dropped is the pre-fix code. Real Quint 0.35.0 (installed outside the repo; the kit installs nothing). No JVM on this host, so `quint verify` could not run: the pilot runs `mode = "simulate"`, which samples and is not a proof.

```text
Command: bash lib/prove/run.sh negctl goal-claim NoTakeover
Output:
PROVE-RED inv=NoTakeover trace=yes
[State 0] { holders: Set(), record: "none" }
[State 1] { holders: Set("A"), record: "A" }
[State 2] { holders: Set("A", "B"), record: "B" }
[violation] Found an issue (11ms at 1273 traces/second).
```

That trace is the Step 0 takeover: A holds the claim, B claims, the record names B while A still believes it holds it. The full model-proof block (2/2 invariant controls RED, 2/2 witnesses reached, check green, `Model-verdict: PASS`) is committed in its own model grammar at [`goal-claim/runs/20261208T001244Z-model.md`](goal-claim/runs/20261208T001244Z-model.md). It is evidence beside this file, never a substitute for it.

## Green runs

### 1. Runner suite (fake `quint` shim, no Node or JVM)

```text
Command: bash tests/test-prove.sh
Exit: 0
Output:
== fail closed ==
  PASS  missing quint: 'check demo' never exits 0
  PASS  missing quint: 'negctl demo Safe' never exits 0
  PASS  missing quint: 'witness demo ReachA' never exits 0
  PASS  missing quint: 'record demo --out <tmp>/x.md' never exits 0
  PASS  timeout past budget_seconds fails closed
  PASS  enabled = false refuses, never a green skip
== negctl ==
  PASS  negctl: dropping the tagged guard gives a named RED with a trace
  PASS  negctl: the working tree model is unchanged
  PASS  negctl: a type error is not a RED
  PASS  negctl: a violation naming another invariant is not a RED of this one
  PASS  negctl: a model that still holds without the guard is vacuous
== record ==
  PASS  record demo-model.md: no code-proof token proof-ledger.sh accepts
  PASS  record walk-model.md: no code-proof token proof-ledger.sh accepts
== negative control: break the RED classifier ==
  PASS  real runner rejects a load error as RED
  PASS  negative control: an exit-code-only classifier turns the load-error case RED
test-prove: 39 passed, 0 failed
Verdict: PASS
```

### 2. Replay of three model traces against the real script

```text
Command: bash tests/test-prove-goal-claim-replay.sh
Exit: 0
Output:
== replay model traces against lib/goal/goal-registry.sh ==
  PASS  T1 claim(A) release(A) claim(B): B holds the slug
  PASS  T2 claim(A) claim(B): B refused, A keeps the record (NoTakeover)
  PASS  T3 owner re-claim allowed; B still refused
== negative control: T2 against the pre-fix script must go RED ==
    T2-prefix: invariant broken after B:claim (record=B holders=A B )
  PASS  negative control: pre-fix T2 is RED (B took over A's claim)
test-prove-goal-claim-replay: 4 passed, 0 failed
Verdict: PASS
```

### 3. Missing tool on a real opted-in model

```text
Command: bash lib/prove/run.sh check goal-claim   # quint not on PATH
Exit: 2
Output:
PROVE-FAIL reason=tool-missing tool=quint (install it; the kit never does)
Result: RED as expected (fails closed, never a green skip)
```

### 4. Existing goal suites, guards and lints

```text
Command: for t in test-goal-registry-race test-registry-verbs test-goal-dispatch test-registry-one-pass test-board-work; do bash tests/$t.sh; done
Exit: 0
Output:
tests/test-goal-registry-race.sh: ok
tests/test-registry-verbs.sh: ok
tests/test-goal-dispatch.sh: ok
tests/test-registry-one-pass.sh: ok
tests/test-board-work.sh: ok
Verdict: PASS
```

```text
Command: shellcheck -S warning lib/prove/run.sh tests/test-prove.sh tests/test-prove-goal-claim-replay.sh lib/goal/goal-registry.sh; bash tests/test-bash32-parse.sh; bash tests/test-mktemp-template-guard.sh; bash tests/test-mktemp-cleanup.sh; bash tests/test-operator-pin.sh; bash tests/test-no-personal-paths.sh; bash tests/test-listing-budget.sh; bash tests/test-reserved-config-guard.sh; bash tests/test-lanes-data.sh; bash tests/test-config*.sh
Exit: 0
Output:
sc=0
test-bash32-parse rc=0
test-mktemp-template-guard rc=0
test-mktemp-cleanup rc=0
test-operator-pin rc=0
test-no-personal-paths rc=0
test-listing-budget rc=0
test-reserved-config-guard rc=0
test-lanes-data rc=0
test-config rc=0, test-config-registry rc=0, test-config-seams rc=0, test-config-find-row rc=0, test-config-stamp rc=0
Verdict: PASS
```

```text
Command: bash scripts/check.sh && repokit check
Exit: 0
Output:
Passed: 970 / 970
All meta tests passed.
check: all clear
S4 Verify   5/5   -
S5 Merge    5/5   -
Next: nothing to do
Verdict: PASS
```

### 5. Diff-scoped suites and the test-hooks fix

`tests/run-all.sh --changed` ran 116 suites: 115 green, `test-hooks` red with `FAIL registry: list omits the refused goal-c (expected exit 1, got 0)`. Cause: the assertion grepped the whole `list` table for `goal-c`, and the BRANCH column held this branch's name (`...-goal-claim-...`). The refused claim was never written. The grep now matches the SLUG column only (`^goal-c[[:space:]]`); a listed `goal-c` row is still caught.

```text
Command: bash tests/run-all.sh --only test-hooks
Exit: 0
Output:
run-all: 2 suites, 4 at a time, 0 serial
test-hooks                                     ok
run-all: all 2 suites passed, 0 skipped for missing tooling
Verdict: PASS
```

## NEGATIVE CONTROL 1: the replay goes RED on the pre-fix script

```text
Command: bash lib/gate/negctl.sh "$PWD" "bash tests/test-prove-goal-claim-replay.sh" "git show origin/master:lib/goal/goal-registry.sh > lib/goal/goal-registry.sh"
Exit: 0 (green before mutation)
Mutation: git show origin/master:lib/goal/goal-registry.sh > lib/goal/goal-registry.sh
Exit: 1 (under mutation, RED expected)
Output:
  PASS  T1 claim(A) release(A) claim(B): B holds the slug
    T2: invariant broken after B:claim (record=B holders=A B )
  FAIL  T2
    T3: invariant broken after B:claim (record=B holders=A B )
  FAIL  T3
  FAIL  negative control: the guard strip did not apply
test-prove-goal-claim-replay: 1 passed, 3 failed
Restore: git checkout HEAD -- lib/goal/goal-registry.sh
Exit: 0 (green after restore)
Verdict: RED, as expected
```

## NEGATIVE CONTROL 2: a runner that trusts the exit code turns its suite RED

The naive classifier (any non-zero exit is RED) is the bug this runner must not have: Quint exits 1 for a parse or type error too.

```text
Command: bash lib/gate/negctl.sh "$PWD" "bash tests/test-prove.sh" "perl -0pi -e 's/^is_red\(\) \{\n/is_red() { [ \"\\\$RC\" -ne 0 ] && return 0\n/m' lib/prove/run.sh"
Exit: 0 (green before mutation)
Output:
  test-prove: 39 passed, 0 failed
Mutation: perl -0pi -e 's/^is_red\(\) \{\n/is_red() { [ "\$RC" -ne 0 ] && return 0\n/m' lib/prove/run.sh
Changed: lib/prove/run.sh
Exit: 1 (under mutation, RED expected)
Output:
    FAIL  record: a failed control records Model-verdict: FAIL and exits 1 (rc=0, want 1)
    FAIL  record: FAIL file says so
  == negative control: break the RED classifier ==
    FAIL  real runner rejects a load error as RED
    FAIL  negative control: the classifier mutation did not apply
  test-prove: 33 passed, 6 failed
Restore: git checkout HEAD -- lib/prove/run.sh
Exit: 0 (green after restore)
Verdict: RED, as expected
```

## Rollback

Revert the squash commit. The runner, model, tests and the `[prove]` / `[dev.prove*]` blocks are additive and nothing reads them outside this change. The one behavior change is the same-slug refusal in `reg_claim`: reverting it restores the silent takeover, so revert it only together with the replay test.

Verdict: PASS
