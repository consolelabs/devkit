# Proof of done: bash 5.3 temp-env locale prefix sweep and lint guard

Headless shell sweep and CI lint guard, no visible surface.

## Summary

- Replaced 112 temp-env locale command prefixes across 52 tracked shell files under `hooks/`, `lib/`, `scripts/`, and `tests/` with `env LC_ALL=... <cmd>` (or `(export LC_ALL=...; <fn>)` for shell functions).
- Added always-on lint `tests/test-locale-temp-env-lint.sh` scanning all 715 tracked shell files under `lib/`, `scripts/`, `bin/`, `hooks/`, and `tests/` with 0 violations.
- Verified zero new `bash-*.ips` crash dumps (31 before, 31 after, delta 0) across all targeted suites and `tests/run-all.sh --changed` (226 suites) under Homebrew bash 5.3.20.

## Green run

### Lint and planted controls

Command: `bash tests/test-locale-temp-env-lint.sh`
Exit: 0
Output:
```
locale-temp-env: 715 files scanned, 0 violations
ok - the kit tree is clean
ok - control: env, env -i, export, bare assignment, array, and locale-temp-env-ok pass
ok - negative control: LC_ALL=C sort foo fails (exit 1: lib/bad1.sh:2: temp-env locale prefix)
ok - negative control: LANG=C awk fails (exit 1: lib/bad2.sh:2: temp-env locale prefix)
ok - negative control: $(LC_ALL=C tr -d x) fails (exit 1: lib/bad3.sh:2: temp-env locale prefix)
test-locale-temp-env-lint.sh: 5 passed, 0 failed
```

### Targeted regression, hygiene, and meta suites under bash 5.3.20

Command: `bash tests/test-ceremony-fits-diff.sh && bash tests/test-guard-hardening.sh && bash tests/test-mega-merge.sh && bash tests/test-wrap-fresh-guard.sh`
Exit: 0
Output:
```
=== 80/80 passed, 0 failed ===
test-wrap-fresh-guard: all 77 passed
```

Command: `bash tests/test-pipefail-sigpipe-lint.sh && bash tests/test-mktemp-cleanup.sh && bash tests/test-operator-pin.sh && bash tests/test-bash32-parse.sh && bash tests/test-meta.sh`
Exit: 0
Output:
```
test-pipefail-sigpipe-lint.sh: 5 passed, 0 failed
PASS: 265 shell files scanned, 246 mktemp sites, 32 baselined, 0 new unguarded
operator-pin: 4 passed, 0 failed
test-bash32-parse: PASS under /bin/bash (3.2) (278 shipped shell files parsed; wrap session and report-lint runtime verified)
Passed: 971 / 971
All meta tests passed.
```

Command: `shellcheck -S warning tests/test-locale-temp-env-lint.sh && bash scripts/check-no-tenant-leak.sh && bash scripts/secret-scan.sh`
Exit: 0
Output:
```
check-no-tenant-leak: PASS (2452 tracked files, 0 leaks)
secret-scan: 2461 tracked files, no secret found
```

Command: `bash tests/run-all.sh --changed`
Exit: 0
Output:
```
run-all: --changed against b6588975: 53 changed files -> 226 suites (216 named, the rest always-on)
run-all: all 226 suites passed, 0 skipped for missing tooling
```

### Crash dump delta

Baseline: 31 `bash-*.ips` files in `~/Library/Logs/DiagnosticReports` before running tests.
Treatment: 31 `bash-*.ips` files after running all targeted suites and 226 changed suites under Homebrew bash 5.3.20.
Delta: 0 new crash dumps.

## Negative control

Planted negative controls inside `tests/test-locale-temp-env-lint.sh` (temp git repo with unexempted `LC_ALL=C sort foo`, `LANG=C awk '{print}'`, and `out="$(LC_ALL=C tr -d x)"`):

Command: `bash tests/test-locale-temp-env-lint.sh <planted-bad-tree>`
Exit: 1
Verdict: RED
Output:
```
lib/bad1.sh:2: temp-env locale prefix (use env LC_ALL=... or (export LC_ALL=...; fn)): LC_ALL=C sort foo
lib/bad2.sh:2: temp-env locale prefix (use env LC_ALL=... or (export LC_ALL=...; fn)): LANG=C awk '{print}'
lib/bad3.sh:2: temp-env locale prefix (use env LC_ALL=... or (export LC_ALL=...; fn)): out="$(LC_ALL=C tr -d x)"
locale-temp-env: 3 files scanned, 3 violations
```
