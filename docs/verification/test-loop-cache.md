# Verification: test-loop-cache

Cuts the local test loop: header-only `# always:`, lint cache keyed on `# scans:`, one cache key for `bin/test-affected` and `run-all --changed`, a diff-scoped `test-registry-freshness-guard`, and three CI shard rules (lint-job drop on Linux, `# nightly:` suites, macOS timings).

## Recorded run

```text
Command: bash tests/test-run-all-cache-schedule.sh
Exit: 0
Output:
[6] header tags: # always: counts only in the header; a # scans: lint keys on its own files
  ok: a header # always: is always-on; one below the first code line (a heredoc fixture) is not
  ok: an edit outside a lint's # scans: keeps it cached while the whole-tree lint reruns
  ok: negative control: editing a scanned file, or adding one, invalidates the scoped lint
[7] bin/test-affected and run-all --changed share one cache key
  ok: a test-affected PASS is a run-all hit on the same tree, an always-on lint included
  ok: and a run-all PASS is a test-affected hit
[8] a diff-scoped # scans: suite is picked by a matching path only
  ok: test-affected picks a # scans: suite by its globs, never for a path outside them, and leaves always-on lints to run-all
test-run-all-cache-schedule: all 29 passed
Verdict: PASS

Command: bash tests/test-run-all-shard.sh
Exit: 0
Output:
[8] Linux shards drop the suites the workflow's lint job runs; macOS shards and unsharded runs keep them
  ok: a Linux shard runs only the suite the lint job does not, and says why it skipped the others
  ok: negative control: a macOS shard and an unsharded Linux run keep all 3 suites
[9] a # nightly: suite in a CI --all run on a PR or branch push runs only when the change touches it
  ok: a PR or master push whose change misses the suite and its scans drops it
  ok: negative control: schedule, tag and local runs keep it, and so does a PR or push touching its scans
[10] macOS balances shards on tests/run-all.timings.macos; Linux and an explicit file keep theirs
  ok: the heaviest suite heads shard 1 by each OS's own seconds; RUN_ALL_TIMINGS_FILE wins
test-run-all-shard: all 22 passed
Verdict: PASS
```

## NEGATIVE CONTROL

The new cases run against master's runners (`tests/run-all.sh`, `bin/test-affected`, `tests/lib/suites.sh`, `tests/lib/test-cache.sh` checked out from 04c00e37), with this branch's test files.

```text
Command: git checkout 04c00e37 -- tests/run-all.sh bin/test-affected tests/lib/suites.sh tests/lib/test-cache.sh; bash tests/test-run-all-cache-schedule.sh; bash tests/test-run-all-shard.sh
Exit: 1
Output:
  FAIL: header-only always: list=tests/test-heredoc.sh
  FAIL: scoped key, outside edit: scoped=2 tree=2
  FAIL: scoped key, inside edit: scoped=4
  FAIL: shared key: named=1 namedlint=2 (test-namedlint ran again in run-all after its test-affected PASS)
  FAIL: shared key reverse: named=2 namedlint=4
  FAIL: scans pick (lib/bar/reg.sh UNCOVERED, test-regguard never picked)
test-run-all-cache-schedule: 23 passed, 6 FAILED
  FAIL: lint-job drop: list=[tests/test-lint-a.sh ...]
  FAIL: nightly drop: pr=[tests/test-mut.sh ...]
  FAIL: per-OS timings: linux=[tests/test-a.sh ] mac=[tests/test-a.sh ] pinned=[tests/test-a.sh ]
test-run-all-shard: 19 passed, 3 FAILED
Verdict: RED, as required
```

Real repo, on a clone of this branch:

```text
Command: (a) echo '<!-- x -->' >> docs/README.md; bash tests/run-all.sh --changed --list   (master clone, then branch clone)
Exit: 0
Output:
before: 31 suites; test-settings-parity=1 test-run-all-cache-schedule=1 test-registry-freshness-guard=1
after: 29 suites; test-settings-parity=1 test-run-all-cache-schedule=0 test-registry-freshness-guard=0

Command: (b) warm run-all --changed on a lib/wrap/report-lint.sh edit, then append a line to .cursor/rules/repokit.mdc and rerun
Exit: 1 (test-contributor-contract and test-sync-generated fail: the edit really breaks the AGENTS.md mirror)
Output:
run-all: 30 suites (9 run, 21 cached)
reran: test-agent-text-links test-config-registry test-kit-contract test-mktemp-template-guard test-no-personal-paths test-no-scattered-ids test-runtime-manifest-parity (+ the 2 failing)
still cached: all 18 lints with a # scans: header except test-runtime-manifest-parity, the one that scans the .mdc

Command: (c) append a line to a registry input, then to a doc; bash bin/test-affected --list | grep test-registry-freshness-guard
Exit: 0
Output:
commands/wrap.md:   tests/test-registry-freshness-guard.sh  (scans commands/wrap.md)
hooks/anchor-root.sh:   tests/test-registry-freshness-guard.sh  (scans hooks/anchor-root.sh)
docs/README.md: 0 picks
```

## Timing

Each clone's `origin/master` is set to its own HEAD, so the diff is one appended comment line in `lib/wrap/report-lint.sh`. Fresh cache dir per scenario, `nice -n 10`. Host load was 200 to 580 (other sessions), so wall times swing with load; suite counts and CI-seconds (sum of `tests/run-all.timings` for the suites that ran) are load-free.

| Step | Before (04c00e37) | After |
|---|---|---|
| cold `run-all --changed` | 30 run, 179 CI-s, 116 s (load 286) | 29 run, 126 CI-s, 73 s (load 288) |
| no-op rerun | 30 cached, 11 s (load 282) | 29 cached, 11 s (load 285) |
| second edit, same file | 30 run, 0 cached, 179 CI-s, 81 s (load 269) | 22 run, 7 cached, 117 CI-s, 279 s (load 424) |
| `test-affected`, then `run-all` | TA 5 pass; run-all 3 of 5 hit, 27 run, 157 CI-s | TA 6 pass; run-all 6 of 6 hit, 23 run, 72 CI-s |

The table's after column ran on 53986aee. 4a5a17f1 then cut the key cost (one header awk per suite, scope rows hashed inside the key); hit and miss logic is unchanged. All-cached reruns, interleaved, same edit, on 4a5a17f1:

```text
Command: 3 interleaved pairs of nice -n 10 bash tests/run-all.sh --changed, all suites cached
Exit: 0
Output:
before 102 s (load 991), 93 s (938), 70 s (898); median 93 s
after   98 s (load 669), 72 s (308), 90 s (552); median 90 s
```

CI shard rules, from recorded seconds (`tests/run-all.timings` for Linux, CI medians for macOS):

| Rule | Before | After |
|---|---|---|
| Linux shards, 18 lint-job suites | run in a shard and in the lint job | lint job only: 62 s of recorded suite time off the Linux shards per full run |
| ceremony mutation suites (`# nightly:`) | every `--all` run: 186 s Linux, 271 s macOS | PR and push `--all` only when the change touches their scans; schedule, tag, dispatch keep them. `--changed` now picks them on a `lib/classify/` or `lib/gate/ship-rules.sh` edit (it never did) |
| macOS 2-shard split, summed in macOS medians | 3,718 s and 3,821 s (gap 103 s) | 3,770 s and 3,769 s (gap 1 s) |

macOS medians: 28 `macos-latest` shard jobs of 11 nightly and master runs (2026-12-15 to 2026-12-18), written to `tests/run-all.timings.macos`.

## Not proven

- Full `tests/run-all.sh --all` on Linux runs in this PR's CI (the plan weight is over 600 s, so CI takes the full sharded matrix); not run locally.
- The `# scans:` lists are read from each lint's source. A lint that reads a file its list misses can pass stale from cache; CI never uses the cache.
- Fix 8 balance is a simulation over macOS medians, not a measured CI run.
