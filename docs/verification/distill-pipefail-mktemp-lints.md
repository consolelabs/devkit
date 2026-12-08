# Verification: pipefail SIGPIPE ratchet lint and expanded mktemp cleanup scope

Test-only lint additions:

1. `tests/test-pipefail-sigpipe-lint.sh` + `tests/baselines/pipefail-sigpipe.tsv`: pure-bash gardener ratchet scanning `git ls-files '*.sh'` under `lib/`, `hooks/`, `scripts/`, `bin/` for files with `pipefail` that pipe an unbounded producer into quiet `grep` (`| grep -q` and flag variants). Seeded with 21 files (24 candidate sites).
2. `tests/test-mktemp-cleanup.sh` + `tests/baselines/mktemp-cleanup.tsv`: expands scan pathspec from `hooks lib/gate lib/wrap` to `hooks lib bin`, fixes missing newline between multi-file outputs, and ratchets pre-existing unguarded `mktemp` sites. Seeded with 11 files (32 unguarded sites).
3. `docs/reference/FEATURES.md`: regenerated via `bash lib/registry/feature-registry.sh check --fix` to stay fresh after test suite inventory change.

## Green run

| Check | Command | Exit | Result |
|---|---|---|---|
| Pipefail SIGPIPE ratchet | `bash tests/test-pipefail-sigpipe-lint.sh` | 0 | 236 files (164 with pipefail), 24 baseline, 0 new; 5 passed, 0 failed |
| Mktemp cleanup ratchet | `bash tests/test-mktemp-cleanup.sh` | 0 | 265 shell files, 243 mktemp sites, 32 baselined, 0 new unguarded |
| Mktemp template guard | `bash tests/test-mktemp-template-guard.sh` | 0 | 11 passed, 0 failed |
| Operator layer pin | `bash tests/test-operator-pin.sh` | 0 | 4 passed, 0 failed (406 suites scanned) |
| Meta structural suite | `bash tests/test-meta.sh` | 0 | 971 / 971 passed (including FEATURES.md freshness) |
| Bash 3.2 parse check | `bash tests/test-bash32-parse.sh` | 0 | 278 shipped shell files parsed under /bin/bash 3.2 |
| Shellcheck | `shellcheck -S warning tests/test-pipefail-sigpipe-lint.sh tests/test-mktemp-cleanup.sh` | 0 | clean |
| Tenant leak check | `bash scripts/check-no-tenant-leak.sh` | 0 | 2445 tracked files, 0 leaks |
| Secret scan | `bash scripts/secret-scan.sh` | 0 | 2454 tracked files, no secret found |

Verdict: PASS

## Negative control

Both lints run planted RED negative controls in isolated temp fixtures, plus standalone RED checks below.

### Negative control 1: pipefail SIGPIPE ratchet catches planted `| grep -q`

```
Command: bash tests/test-pipefail-sigpipe-lint.sh <tmp-fixture-with-set-euo-pipefail-and-git-ls-files-pipe-grep-q>
Exit: 1
Output:
lib/leak.sh:3: pipefail SIGPIPE risk (| grep -q; use <<<, capture+case, or # pipefail-ok: <reason>): git ls-files | grep -q x
pipefail-sigpipe: 1 files scanned (1 with pipefail), 0 baseline, 1 new
Verdict: RED, as expected (planted pipe into quiet grep under pipefail is caught)
```

### Negative control 2: mktemp cleanup ratchet catches fixture exceeding baseline (2 > 1)

```
Command: _mc_check_ratchet <tmp>/baseline.tsv <tmp>/ratchet.sh (baseline=1, file has 2 unguarded mktemp sites)
Exit: 1
Output:
<tmp>/ratchet.sh:2: unguarded mktemp -> x
<tmp>/ratchet.sh:3: unguarded mktemp -> y
Verdict: RED, as expected (exceeding the per-file mktemp baseline fails)
```

## Recorded run

```
Command: bash tests/test-pipefail-sigpipe-lint.sh
Exit: 0
Output:
pipefail-sigpipe: 236 files scanned (164 with pipefail), 24 baseline, 0 new
ok - the kit tree is clean
ok - control: printf/echo, case, here-string, || grep, pipefail-ok, and non-pipefail pass
ok - negative control: git ls-files | grep -q x under pipefail fails (exit 1: lib/bad.sh:3: pipefail SIGPIPE risk)
ok - ratchet control: count below baseline (1 <= 2) passes
ok - ratchet control: count above baseline (3 > 2) fails (exit 1: lib/bad.sh:5: pipefail SIGPIPE risk)
test-pipefail-sigpipe-lint.sh: 5 passed, 0 failed
```

```
Command: bash tests/test-mktemp-cleanup.sh
Exit: 0
Output:
PASS: 265 shell files scanned, 243 mktemp sites, 32 baselined, 0 new unguarded
```
