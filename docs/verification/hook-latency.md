# Verification: hook-latency

Three speed fixes: a module-off hook costs 7 to 8 ms instead of 25 to 30 ms (narrow `output-offload` matcher, cached module lookup), a PR that touches only `bin/` or `hooks/` skips the macOS lane, and `precedent find --surface inventory` answers from a warm cache.

Surface: headless hook wrapper, CI planner and CLI. No visible UI.

## Green runs

```text
Command: bash tests/test-anchor-module-gate.sh | grep -E "cache|timing|p50|Results"
Exit: 0
Output:
ok - cache: second call (hit) answers off without forking hook-module.sh
ok - cache: the hit path forked nothing
ok - cache: flip off -> on is seen by the very next call
ok - cache: flip on -> off is seen by the very next call
ok - cache: a config file created after caching is seen
ok - cache: a removed config file is seen
ok - cache: project B (no config) is not served project A's answer
ok - negative control: a cache with no mtime key misses the flip (stays off), so the flip test would fail it
# off-hook p50: cached 11.8 ms, uncached 39.5 ms
ok - timing: cached off-hook p50 is under 70% of the uncached lookup
Results: 58 passed, 0 failed
Verdict: PASS
```

Off-hook p50, 100 runs of `anchor-root.sh` on a module-off hook, master tree against this branch (same machine, same minute, machine under load):

```text
Command: KITDIR=<master tree> bash p50.sh slop-cleaner 100   (then output-offload; then the same on this branch)
Exit: 0
Output:
before: slop-cleaner p50 29.6 ms, output-offload p50 29.8 ms
after:  slop-cleaner p50  7.8 ms, output-offload p50  7.7 ms
(quiet machine: before 24.7 ms, after 6.5 ms)
Verdict: PASS (under 15 ms)
```

```text
Command: bash tests/test-meta-plugin-hooks.sh | grep -E "output-offload|Passed"
Exit: 0
Output:
  PASS output-offload matcher in hooks/hooks.json is narrow (not *, skips Bash/Edit/Write, covers Read/Grep/Glob/WebFetch/mcp)
  PASS output-offload matcher in settings.json is narrow (not *, skips Bash/Edit/Write, covers Read/Grep/Glob/WebFetch/mcp)
Passed: 56 / 56
Verdict: PASS
```

```text
Command: bash tests/test-ci-test-workflow.sh | grep -E "install.sh|hooks/x.sh|bin/devkit|all 1"
Exit: 0
Output:
  ok: PR touching install.sh runs ubuntu-latest and macos-latest
  ok: PR touching install.sh -> macos=run
  ok: macos_reason: PR touches install.sh
  ok: PR touching hooks/x.sh -> macos=skip
  ok: PR touching bin/devkit -> macos=skip
test-ci-test-workflow: all 134 passed
Verdict: PASS
```

```text
Command: bash tests/test-precedent-cache.sh
Exit: 0
Output:
ok - golden: cold and warm equal the uncached output (widget ledger)
ok - golden: cold and warm equal the uncached output (--json widget gadget)
ok - golden: cold and warm equal the uncached output (--clauses --quiet widget sync; gadget backup)
ok - a warm call does not rewrite the cache
# inventory scan: warm 0.155s, uncached 1.594s
ok - touching the registry file misses the cache
ok - a file added to a scanned dir is seen
ok - an edited file is re-read
ok - a removed file is dropped
ok - negative control: a cache with no signature check misses the new file
Results: 13 passed, 0 failed
Verdict: PASS
```

Golden check on the real estate (this machine, 14 query shapes: plain, one word, exact name, `--json`, `--clauses`, `--limit`, `--kind`, `--layer`, `--cluster`, memory, launchd, long query): the uncached scan, the cold cached call and the warm call printed byte-equal output in all 14. The same cases also matched the master tree's output where the paths do not differ.

Warm call on the real estate (2.5k repo files plus the registry repos, skills, notes and launchd): 0.22 to 0.27 s on a quiet machine, 0.32 to 0.35 s under load. Uncached: 1.6 s quiet, 2.6 s under load.

## Negative controls

| Control | Result |
|---|---|
| Module cache with the mtime check removed | misses the config flip (stays off); the flip test would fail it |
| `output-offload` matcher set back to `*` | both matcher assertions FAIL (expected 0, got 1) |
| `install.sh` diff | still `macos=run` |
| Registry file touched | cache rewritten (miss) |
| Inventory cache with the signature check removed | serves stale output for a new file |

## Rollback

Revert the three commits (`git revert <sha>` each). Runtime kill switches without a revert: `PRECEDENT_NO_CACHE=1` disables the inventory cache. Deleting `${XDG_CACHE_HOME:-~/.cache}/devkit/hook-module` and `.../precedent` resets both caches; a missing cache is a miss and runs the old path.

## Known limits

- Hook module cache: a project root that moves under an unchanged invocation dir (a new `git init` in a subdir) is not seen until a config file changes.
- Inventory cache file is about 13 MB on this estate (skill bodies); the dir keeps the 8 newest.
- bin/ and hooks/ bash 3.2 slips now surface on the master push, not on the PR. `tests/test-bash32-parse.sh` passes on this branch under `/bin/bash` 3.2.
