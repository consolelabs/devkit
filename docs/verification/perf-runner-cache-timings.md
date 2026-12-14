# Verification: perf-runner-cache-timings

Runner and CI speedup across `tests/run-all.sh`, `bin/test-affected`, `tests/lib/test-cache.sh`, `tests/run-all.timings`, and `.github/workflows/test.yml` (`GIT_OPTIONAL_LOCKS=0`, `uv` cache + pre-warm, timings-based parallel scheduling with refreshed 418-suite timings, and local `--changed` content-hash PASS cache with `--no-cache`): headless, no visible UI surface.

## Green runs

### 1. Workflow and shell static lint (actionlint + shellcheck)

```text
Command: actionlint -shellcheck shellcheck .github/workflows/test.yml && shellcheck -S warning tests/lib/test-cache.sh tests/run-all.sh bin/test-affected tests/test-ci-test-workflow.sh tests/test-run-all-cache-schedule.sh
Exit: 0
Output:
LINT_OK
Verdict: PASS
```

### 2. Runner cache, lock, and scheduling suite (23 assertions + negative controls)

```text
Command: bash tests/test-run-all-cache-schedule.sh
Exit: 0
Output:
[1] GIT_OPTIONAL_LOCKS=0 exported in tests/run-all.sh and bin/test-affected; git writes still work
  ok: tests/run-all.sh exports GIT_OPTIONAL_LOCKS=0 and git add/commit works
  ok: tests/run-all.sh --run-one exports GIT_OPTIONAL_LOCKS=0 directly
  ok: bin/test-affected exports GIT_OPTIONAL_LOCKS=0 and git add/commit works
  ok: tests/run-all.sh exports GIT_OPTIONAL_LOCKS=0 before invoking bin/test-affected
[2] --no-cache CLI validation and --help
  ok: --help documents --no-cache and exits 0
  ok: --no-cache --help refused with exit 64
[3] local --changed PASS cache hit, speedup, and host-state-guard compatibility
  ok: cold --changed run passed (8s), ran slow+lint once, and host-state-guard stayed green
  ok: second --changed run hit cache (0 executions, 2s vs cold 8s)
[4] cache invalidation and bypass negative controls
  ok: editing referenced source lib/foo/foo.sh invalidates cache
  ok: editing suite tests/test-slow.sh itself invalidates cache
  ok: editing VERSION invalidates cache
  ok: editing sibling lib/bar/bar.sh runs test-fast+test-lint while keeping test-slow cached
  ok: module-picked file change invalidates test-mod-check cache
  ok: non-source referenced file change invalidates test-doc cache
  ok: negative control: CI=true bypasses cache
  ok: negative control: --no-cache bypasses cache in any flag position
  ok: negative control: RUN_ALL_NO_CACHE=1 bypasses cache
  ok: negative control: --all never uses cache
  ok: negative control: --failed never uses cache
  ok: failing suite is never cached across repeated runs
  ok: unwritable cache dir fails closed and runs all suites
[5] longest-first scheduling from tests/run-all.timings + wc -c fallback negative control
  ok: timings-based schedule starts tiny slow (38s) before huge fast (1s), then unlisted by size, then 0s
  ok: negative control: missing timings falls back to wc -c descending (huge-fast first, tiny-slow near tail)
test-run-all-cache-schedule: all 23 passed
Verdict: PASS
```

### 3. CI workflow invariants and negative controls (66 assertions)

```text
Command: bash tests/test-ci-test-workflow.sh
Exit: 0
Output:
  ok: live .github/workflows/test.yml passes all YAML and security invariants
  ok: actionlint + shellcheck pass on .github/workflows/test.yml
  ok: negative control M12 specifically triggered missing setup-uv enable-cache
  ok: negative control M13 specifically triggered missing uv sync pre-warm
  ok: negative control M14 specifically triggered missing cache-dependency-glob
test-ci-test-workflow: all 66 passed
Verdict: PASS
```

### 4. Timings completeness and 5-shard weight balance

```text
Command: verify 418 suites covered (0 missing, 0 stale) and compare 5-shard true-weight spread
Exit: 0
Output:
disk=418 timings=418 missing=[none] stale=[none]
before(origin/master): spread=137s (min=1027s max=1164s): s1=1164s(81) s2=1043s(83) s3=1031s(84) s4=1027s(85) s5=1093s(85)
after(refreshed)     : spread=3s (min=1070s max=1073s): s1=1070s(82) s2=1070s(83) s3=1072s(84) s4=1073s(84) s5=1073s(85)
Verdict: PASS
```

### 5. Local cold (--no-cache) and warm cache speedup (54 affected suites)

```text
Command: bash tests/run-all.sh --changed origin/master --no-cache --time
Exit: 0
Output:
run-all: --changed against 9adee5e1: 8 changed files -> 54 suites (31 named, the rest always-on)
run-all: 54 suites, 4 at a time, 0 serial
run-all: all 54 suites passed, 0 skipped for missing tooling
NOCACHE_WALL_SECS=162
Verdict: PASS
```

```text
Command: bash tests/run-all.sh --changed origin/master --time (run 1 warm, then run 2 cached)
Exit: 0
Output:
Run 1: run-all: all 54 suites passed, 0 skipped for missing tooling (WARM1_WALL_SECS=174)
Run 2:
run-all: 54 suites, 54 cached (0 to run), 4 at a time, 0 serial
run-all: slowest:
  (all suites cached)
run-all: all 54 suites passed (54 cached, 0 run), 0 skipped for missing tooling
WARM2_RC=0 WARM2_WALL_SECS=11
Verdict: PASS
```

### 6. Pre-push check and targeted runner/lint suites

`bash scripts/check.sh` exited 0 (`check: all clear`, `971 / 971` meta tests). Targeted suites passed: `test-test-affected.sh` (`75 passed`), `test-test-affected-cache.sh` (`17 passed`), `test-test-affected-parallel.sh` (`41 passed`), `test-run-all-changed.sh` (`15 passed`), `test-run-all-unknown-flag.sh` (`25 passed`), `test-run-all-time.sh` (`4 passed`), `test-run-all-shard.sh` (`17 passed`), `test-run-all-times.sh` (`41 passed`), `test-run-all-timeout.sh` (`16 passed`), `test-run-all-tmpdir.sh` (`2 passed`), `test-host-state-guard.sh` (`30 passed`), `test-bash32-parse.sh` (`281` shipped shell files parsed), `test-locale-temp-env-lint.sh` (`5 passed`), `test-pipefail-sigpipe-lint.sh` (`5 passed`), `test-mktemp-template-guard.sh` (`11 passed`), `test-operator-pin.sh` (`4 passed`), `test-sync-generated.sh` (`21 passed`).

## Negative control

1. Reverting `.github/workflows/test.yml` to `origin/master` removes `enable-cache: true`, `cache-dependency-glob: lib/stats/uv.lock`, and `uv sync --project lib/stats --frozen` pre-warm; `tests/test-ci-test-workflow.sh` turns RED and returns GREEN after restore.

```text
Command: bash scripts/negctl.sh "bash tests/test-ci-test-workflow.sh" "git checkout origin/master -- .github/workflows/test.yml"
Exit: 1
Output:
test-ci-test-workflow: 65 passed, 1 FAILED
Verdict: RED, as expected
```

Restored with `git checkout`; the tree is clean and `tests/test-ci-test-workflow.sh` passes (`66 passed`, exit 0).

2. Reverting `tests/run-all.sh` to `origin/master` removes `GIT_OPTIONAL_LOCKS=0`, `--no-cache`, `--changed` pass caching, and timings-based scheduling; `tests/test-run-all-cache-schedule.sh` turns RED and returns GREEN after restore.

```text
Command: bash scripts/negctl.sh "bash tests/test-run-all-cache-schedule.sh" "git checkout origin/master -- tests/run-all.sh"
Exit: 1
Output:
[5] longest-first scheduling from tests/run-all.timings + wc -c fallback negative control
  FAIL: timings order: rc=0 got='test-huge-fast test-unlisted-big test-zero-fast test-unlisted-small test-tiny-slow ' want='test-tiny-slow test-huge-fast test-unlisted-big test-unlisted-small test-zero-fast '
test-run-all-cache-schedule: 8 passed, 15 FAILED
Verdict: RED, as expected
```

Restored with `git checkout`; the tree is clean and `tests/test-run-all-cache-schedule.sh` passes (`23 passed`, exit 0).

## Rollback

Revert the branch commits on `master` (or `git revert` the merge commit):

```bash
git revert <merge-sha>
```

No external state, secrets, runners, or branch-protection settings are modified by this change.
