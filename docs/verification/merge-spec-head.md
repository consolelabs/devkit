# Verification -- merge-spec-head

| Item | Change | Files |
|---|---|---|
| 1 | when the commit to merge is not the checked-out one, its specs are read from its git objects | `hooks/ship-gate.sh`, `lib/spec/spec-find.sh` |
| 2 | the lane lookup of `[gate] negative_control = "full"` reads the same commit | `lib/gate/proof-ledger.sh` |
| 3 | a refusal names the spec by its path in the repo, not by a temp path | `lib/gate/ship-rules.sh`, `hooks/ship-gate.sh` |

The existing finder still picks the spec; it runs on a small copy. The copy comes from `git ls-tree` and `git cat-file`. `git archive` obeys `export-ignore` in the PR's own `.gitattributes`, so a PR could hide its spec from it; one case covers that.

## The merge gate, from main and from the branch of the PR

Each case hands a merge by number to the hook, once from a checkout of `main` and once from the branch of the PR. Nothing is merged.

```
Command: bash tests/test-ship-gate-feature-push.sh
Exit: 0
Output:
ok - RED: a DO NOT SHIP spec, from main
ok - RED: a spec with no Lane header, from main
ok - RED: a full lane with no notes, from main
ok - a good spec, from main
ok - RED: SHIP on main, DO NOT SHIP on the PR, from main
ok - RED: a Lane header on main, none on the PR, from main
ok - no Lane header on main, a good spec on the PR, from main
ok - RED: a spec that git archive would leave out, from main
ok - RED: a spec beside a tool, no Lane header, from main
ok - RED: a full lane whose proof has no negative control, from main
ok - no spec at all, from main
ok - the message names the spec by its path in the repo
ok - on the branch, an uncommitted Lane line is read as before
ok - RED: the spec of the PR cannot be read
ok - RED: the tree of the PR cannot be read
ok - no temp file or dir is left behind
passed 69, failed 0
```

The ten cases that run twice give the same answer from the branch of the PR.

## NEGATIVE CONTROL

The same suite against the kit of `origin/master` (8701f8bc). Each refusal that is new here passes there with exit 0. From the branch of the PR, master gives the right answer in every case.

```
Command: KIT_UNDER_TEST=<tree of origin/master> bash tests/test-ship-gate-feature-push.sh
Exit: 1 (RED expected)
Output:
NOT ok - RED: a DO NOT SHIP spec, from main (want exit 2 + 'says DO NOT SHIP', got 0)
NOT ok - RED: a spec with no Lane header, from main (want exit 2 + 'does not say how big the change is', got 0)
NOT ok - RED: a full lane with no notes, from main (want exit 2 + 'docs/implementation-notes/nonotes.md', got 0)
NOT ok - RED: a Lane header on main, none on the PR, from main (want exit 2 + 'does not say how big the change is', got 0)
NOT ok - no Lane header on main, a good spec on the PR, from main (want exit 0, got 2)
NOT ok - RED: a spec that git archive would leave out, from main (want exit 2 + 'says DO NOT SHIP', got 0)
NOT ok - RED: a spec beside a tool, no Lane header, from main (want exit 2 + 'does not say how big the change is', got 0)
NOT ok - RED: a full lane whose proof has no negative control, from main (want exit 2 + 'no committed proof', got 0)
NOT ok - the message names the spec by its path in the repo
NOT ok - RED: the spec of the PR cannot be read (rc 0)
NOT ok - RED: the tree of the PR cannot be read (rc 0)
passed 58, failed 11
Verdict: PASS (the control is red)
```

`SHIP on main, DO NOT SHIP on the PR` is refused on master too: the verdict rule already read the PR's text when the checkout held a file of the same name. `no spec at all` passes on both.

## The older suites

```
Command: RUN_ALL_JOBS=2 bash tests/run-all.sh --changed --time
Exit: 1
Output:
run-all: FAILED -> test-active-spec-pick test-meta-hard-claims test-sync-generated
run-all: 122 suites (120 run, 2 cached), 0 skipped for missing tooling
```

The three failures had two causes. The first suite runs the spec block of the hook with no head set, which now takes the old path. The registry `docs/reference/hard-rules.tsv` quotes a call that has one more argument now. After the fix, those three suites and the suites of the merge gate ran again:

```
Command: for each suite: bash tests/test-<suite>.sh
Exit: 0 (each)
Output:
active-spec-pick rc=0
meta-hard-claims rc=0
sync-generated rc=0
ship-gate-spec-pick rc=0
ship-gate-review-verdict rc=0
codex-hooks rc=0
hooks rc=0
ship-gate-bypasses-merge: passed 389, failed 0
ship-gate-feature-push: passed 69, failed 0
```

## Time per merge call

The new step alone (compare the commits, make the temp dir, list the tree, copy the spec), 40 runs in this repo with about 2,500 files:

```
Command: step.sh <repo> HEAD <slug of the newest spec>
Exit: 0
Output:
step wall: median 52.4 ms, fastest 48.2 ms
```

The whole hook, 25 calls each, old and new in turn, on a shared machine at a load of 25 to 39. The medians are noisy; the fastest runs are the better guide.

| Merge by number from `master` | Old, fastest | New, fastest | Old, median | New, median |
|---|---|---|---|---|
| PR with no spec | 2,467 ms | 2,515 ms | 2,891 ms | 3,430 ms |
| PR with a spec | 1,440 ms | 2,033 ms | 2,481 ms | 3,471 ms |

With a spec, the hook now also runs the lane checks that it skipped before. That is most of the extra time in the second row.

## What changes for a merge from another checkout

- All the checks that need a spec now run there, not only the three that were reported. Missing lane steps and a large spec with no validation refuse too, as they do from the branch of the PR.
- A spec that is only in the checkout (uncommitted, or behind a symlinked `docs/specs`) no longer counts for a PR that does not carry it.
- The same rule holds for a push that names another branch than the checked-out one.

## Not changed: other reads of the checkout at a merge

- The `_meta/BACKLOG.md` notice, which never blocks.
- The values of `[gate] negative_control`, `[proof] visual` and `[proof] assets` in `.kit.toml`.
- The stale trust pin check uses `git archive`. A PR with `hooks export-ignore` in its `.gitattributes` gives it an empty archive, and it then skips with a notice. The CI of this repo still pins it.

## Rollback

Revert the commits and run `bash lib/codex/repin.sh`.
